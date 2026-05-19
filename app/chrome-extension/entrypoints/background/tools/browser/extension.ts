import { createErrorResponse, ToolResult } from '@/common/tool-handler';
import { BaseBrowserToolExecutor } from '../base-browser';
import { TOOL_NAMES } from 'chrome-mcp-shared';
import { STORAGE_KEYS } from '@/common/constants';
import { getVectorIndexStats } from './vector-index-stats';

/**
 * Reports the *running* extension itself. The version here comes from
 * `chrome.runtime.getManifest()` — the actually-loaded code, not the
 * chrome://extensions label (which lags a stale service worker / a
 * blocked policy update). This is the authoritative "what is live" probe.
 *
 * Self-only: `chrome.management.getSelf` + `chrome.runtime.getManifest` +
 * `chrome.permissions.getAll` require NO extra manifest permission.
 */
class ExtensionStatusTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.EXTENSION_STATUS;

  async execute(): Promise<ToolResult> {
    try {
      const manifest = chrome.runtime.getManifest();

      const self = await new Promise<chrome.management.ExtensionInfo | null>((resolve) => {
        try {
          chrome.management.getSelf((info) => resolve(info ?? null));
        } catch {
          resolve(null);
        }
      });

      const granted = await new Promise<chrome.permissions.Permissions | null>((resolve) => {
        try {
          chrome.permissions.getAll((p) => resolve(p ?? null));
        } catch {
          resolve(null);
        }
      });

      // Best-effort vector-index summary; reuses the SAME shared stats logic
      // as chrome_vector_index action=stats so they cannot drift. Must never
      // break the existing status output: null on failure.
      let vectorIndex: {
        count: number;
        approxSizeBytes: number;
        model: string | null;
        lastUpdated: number | null;
      } | null = null;
      try {
        const vs = await getVectorIndexStats();
        vectorIndex = {
          count: vs.count,
          approxSizeBytes: vs.approxSizeBytes,
          model: vs.model,
          lastUpdated: vs.lastUpdated,
        };
      } catch {
        vectorIndex = null;
      }

      const result = {
        success: true,
        // authoritative: the running code's own manifest
        version: manifest.version,
        id: chrome.runtime.id,
        name: manifest.name,
        manifestVersion: manifest.manifest_version,
        declaredPermissions: manifest.permissions ?? [],
        declaredHostPermissions: (manifest as any).host_permissions ?? [],
        grantedPermissions: granted?.permissions ?? [],
        grantedOrigins: granted?.origins ?? [],
        management: self
          ? {
              enabled: self.enabled,
              installType: self.installType,
              mayDisable: self.mayDisable,
              updateUrl: (self as any).updateUrl,
            }
          : null,
        nativeBridgeConnected: this.isNativeConnected(),
        vectorIndex,
      };

      return {
        content: [{ type: 'text', text: JSON.stringify(result) }],
        isError: false,
      };
    } catch (error) {
      return createErrorResponse(
        `Error reading extension status: ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }

  /** Best-effort: is the native-messaging bridge currently reachable. */
  private isNativeConnected(): boolean {
    try {
      const anySelf = this as unknown as { nativeConnected?: boolean };
      return Boolean(anySelf.nativeConnected);
    } catch {
      return false;
    }
  }
}

export const extensionStatusTool = new ExtensionStatusTool();

interface ExtensionUpdateToolParams {
  apply?: boolean;
}

/**
 * Asks Chrome's extension update server whether a newer build is available
 * and optionally applies it. `chrome.runtime.requestUpdateCheck` is wrapped
 * via its callback form (robust to old @types/chrome that don't expose a
 * promise overload). Applying calls `chrome.runtime.reload()` on a short
 * timer so the response can flush over native messaging before the service
 * worker is torn down.
 *
 * Self-only: requires NO extra manifest permission.
 */
class ExtensionUpdateTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.EXTENSION_UPDATE;

  async execute(args: ExtensionUpdateToolParams = {}): Promise<ToolResult> {
    const { apply = false } = args;

    try {
      const check = await new Promise<{ status: string; version?: string }>((resolve, reject) => {
        try {
          chrome.runtime.requestUpdateCheck((status: string, details?: { version?: string }) =>
            resolve({ status, version: details?.version }),
          );
        } catch (e) {
          reject(e);
        }
      });

      const { status, version } = check;

      if (status === 'throttled') {
        return {
          content: [
            {
              type: 'text',
              text: JSON.stringify({
                success: true,
                status,
                version,
                reloadScheduled: false,
                note: 'Chrome throttles extension update checks (~hourly); this is not an error — retry later.',
              }),
            },
          ],
          isError: false,
        };
      }

      const reloadScheduled = apply === true && status === 'update_available';

      const result = {
        success: true,
        status,
        version,
        reloadScheduled,
        note: reloadScheduled
          ? 'Update available and reload scheduled; the native bridge connection drops on reload and this response may not return.'
          : status === 'update_available'
            ? 'Update available; pass apply=true to apply it (reloads the extension).'
            : 'No update available.',
      };

      const response: ToolResult = {
        content: [{ type: 'text', text: JSON.stringify(result) }],
        isError: false,
      };

      if (reloadScheduled) {
        setTimeout(() => chrome.runtime.reload(), 50);
      }

      return response;
    } catch (error) {
      if (chrome.runtime.lastError) {
        return createErrorResponse(`Chrome API Error: ${chrome.runtime.lastError.message}`);
      }
      return createErrorResponse(
        `Error checking for extension update: ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const extensionUpdateTool = new ExtensionUpdateTool();

/**
 * Reloads the running extension via `chrome.runtime.reload()`. The success
 * result is built and returned *before* the reload fires; a short timer lets
 * the native-messaging response flush before the service worker dies.
 *
 * Self-only: requires NO extra manifest permission.
 */
class ExtensionReloadTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.EXTENSION_RELOAD;

  async execute(): Promise<ToolResult> {
    try {
      const response: ToolResult = {
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              success: true,
              reloadScheduled: true,
              message:
                'Extension reload scheduled; native bridge will drop and Chrome will respawn it on reconnect',
            }),
          },
        ],
        isError: false,
      };

      setTimeout(() => chrome.runtime.reload(), 50);

      return response;
    } catch (error) {
      return createErrorResponse(
        `Error scheduling extension reload: ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const extensionReloadTool = new ExtensionReloadTool();

// Friendly key arg == storage string value; only this safe subset is exposed.
// vectorIndex, rr_*, userscripts* are deliberately NOT whitelisted.
const CONFIG_WRITABLE_KEYS: readonly string[] = [
  STORAGE_KEYS.NATIVE_SERVER_PORT,
  STORAGE_KEYS.NATIVE_AUTO_CONNECT_ENABLED,
  STORAGE_KEYS.SEMANTIC_MODEL,
  STORAGE_KEYS.USER_PREFERENCES,
];

const CONFIG_READONLY_KEYS: readonly string[] = [STORAGE_KEYS.SERVER_STATUS];

const CONFIG_ALL_KEYS: readonly string[] = [...CONFIG_WRITABLE_KEYS, ...CONFIG_READONLY_KEYS];

interface ExtensionConfigToolParams {
  action: 'get' | 'set';
  key?: string;
  value?: unknown;
}

/**
 * Gets or sets a whitelisted slice of `chrome.storage.local` extension
 * config. Only a safe subset of keys is reachable; sensitive/internal keys
 * (vectorIndex, rr_*, userscripts*) are deliberately excluded.
 *
 * Self-only: requires NO extra manifest permission.
 */
class ExtensionConfigTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.EXTENSION_CONFIG;

  async execute(args: ExtensionConfigToolParams): Promise<ToolResult> {
    const { action, key, value } = args;

    try {
      switch (action) {
        case 'get': {
          if (key === undefined) {
            const all = await chrome.storage.local.get(CONFIG_ALL_KEYS as string[]);
            return {
              content: [{ type: 'text', text: JSON.stringify({ success: true, values: all }) }],
              isError: false,
            };
          }
          if (!CONFIG_ALL_KEYS.includes(key)) {
            return createErrorResponse(
              `unknown/!whitelisted config key: ${key} (allowed: ${CONFIG_ALL_KEYS.join(', ')})`,
            );
          }
          const got = await chrome.storage.local.get(key);
          return {
            content: [
              {
                type: 'text',
                text: JSON.stringify({ success: true, key, value: got[key] }),
              },
            ],
            isError: false,
          };
        }

        case 'set': {
          if (key === undefined) {
            return createErrorResponse('key is required for action=set');
          }
          if (CONFIG_READONLY_KEYS.includes(key)) {
            return createErrorResponse(
              `config key is read-only and cannot be set: ${key} (writable: ${CONFIG_WRITABLE_KEYS.join(', ')})`,
            );
          }
          if (!CONFIG_WRITABLE_KEYS.includes(key)) {
            return createErrorResponse(
              `unknown/!whitelisted config key: ${key} (allowed: ${CONFIG_WRITABLE_KEYS.join(', ')})`,
            );
          }
          if (value === undefined) {
            return createErrorResponse('value is required for action=set');
          }
          if (key === STORAGE_KEYS.NATIVE_SERVER_PORT) {
            if (
              typeof value !== 'number' ||
              !Number.isInteger(value) ||
              value < 1 ||
              value > 65535
            ) {
              return createErrorResponse(
                `${STORAGE_KEYS.NATIVE_SERVER_PORT} must be an integer between 1 and 65535`,
              );
            }
          }
          if (key === STORAGE_KEYS.NATIVE_AUTO_CONNECT_ENABLED) {
            if (typeof value !== 'boolean') {
              return createErrorResponse(
                `${STORAGE_KEYS.NATIVE_AUTO_CONNECT_ENABLED} must be a boolean`,
              );
            }
          }
          await chrome.storage.local.set({ [key]: value });
          return {
            content: [
              {
                type: 'text',
                text: JSON.stringify({ success: true, key, value }),
              },
            ],
            isError: false,
          };
        }

        default:
          return createErrorResponse(`Unknown action: ${action}`);
      }
    } catch (error) {
      if (chrome.runtime.lastError) {
        return createErrorResponse(`Chrome API Error: ${chrome.runtime.lastError.message}`);
      }
      return createErrorResponse(
        `Error in extension config (${action}): ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const extensionConfigTool = new ExtensionConfigTool();
