import { createErrorResponse, ToolResult } from '@/common/tool-handler';
import { BaseBrowserToolExecutor } from '../base-browser';
import { TOOL_NAMES } from 'chrome-mcp-shared';
import {
  type UserscriptRecord,
  loadAllRecords,
  saveAllRecords,
  reinjectForTab,
  getActiveTab,
  fnv1a,
} from './userscript';

interface UserscriptsMgmtParams {
  action: 'list' | 'get' | 'set' | 'delete' | 'enable' | 'disable';
  id?: string;
  name?: string;
  matches?: string[];
  code?: string;
  world?: 'ISOLATED' | 'MAIN';
  enabled?: boolean;
  includeCode?: boolean;
}

const ok = (payload: Record<string, unknown>): ToolResult => ({
  content: [{ type: 'text', text: JSON.stringify({ success: true, ...payload }) }],
  isError: false,
});

function now(): number {
  return Date.now();
}

/**
 * Full CRUD over persisted user scripts. A `set` is PERSISTENT CODE INJECTION:
 * it goes through the SAME persist+register path the existing `chrome_userscript`
 * tool uses (saveAllRecords into STORAGE_KEYS.USERSCRIPTS + reinjectForTab),
 * so scripts actually activate rather than just being written to storage.
 * enable/disable toggle via STORAGE_KEYS.USERSCRIPTS_DISABLED-aware records and
 * re-register through the same path.
 */
class UserscriptsMgmtTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.USERSCRIPTS_MGMT;

  async execute(args: UserscriptsMgmtParams): Promise<ToolResult> {
    const { action } = args;

    try {
      switch (action) {
        case 'list': {
          const all = await loadAllRecords();
          const items = Object.values(all).map((r) => ({
            id: r.id,
            name: r.name,
            matches: r.matches,
            enabled: r.enabled,
            ...(args.includeCode ? { code: r.script } : {}),
          }));
          return ok({ count: items.length, scripts: items });
        }

        case 'get': {
          const { id } = args;
          if (!id) return createErrorResponse('id is required for action=get');
          const all = await loadAllRecords();
          const rec = all[id];
          if (!rec) return createErrorResponse(`userscript not found: ${id}`);
          return ok({ script: rec });
        }

        case 'set': {
          const { id, name, matches, code, world, enabled } = args;
          if (typeof code !== 'string' || code.length === 0) {
            return createErrorResponse('code is required for action=set');
          }
          const all = await loadAllRecords();
          const existing = id ? all[id] : undefined;

          const finalMatches =
            matches && matches.length > 0
              ? matches
              : existing?.matches && existing.matches.length > 0
                ? existing.matches
                : ['<all_urls>'];
          const finalWorld: 'ISOLATED' | 'MAIN' =
            world === 'MAIN' || world === 'ISOLATED' ? world : existing?.world || 'ISOLATED';
          const finalEnabled = typeof enabled === 'boolean' ? enabled : (existing?.enabled ?? true);
          const finalName = name ?? existing?.name;
          const recId = id || existing?.id || `us_${fnv1a((finalName || '') + '|' + code)}`;

          const record: UserscriptRecord = {
            id: recId,
            name: finalName,
            description: existing?.description,
            script: code,
            sourceType: existing?.sourceType || 'JS',
            matches: finalMatches,
            excludes: existing?.excludes || [],
            runAt: existing?.runAt || 'document_idle',
            world: finalWorld,
            allFrames: existing?.allFrames ?? true,
            persist: true,
            dnrFallback: existing?.dnrFallback ?? true,
            tags: existing?.tags,
            enabled: finalEnabled,
            createdAt: existing?.createdAt ?? now(),
            updatedAt: now(),
          };

          // Persist via the same store the existing userscript tool uses.
          all[recId] = record;
          await saveAllRecords(all);

          // Register/activate via the existing reinject path (no duplicated
          // injection logic) so the script actually runs on matching pages.
          let applied = false;
          try {
            const active = await getActiveTab();
            if (active && active.id) {
              await reinjectForTab(active.id, active.url);
              applied = true;
            }
          } catch (e) {
            console.warn('UserscriptsMgmtTool: set reinject failed:', e);
          }

          return ok({
            message: existing ? `Updated userscript ${recId}` : `Created userscript ${recId}`,
            id: recId,
            enabled: finalEnabled,
            applied,
          });
        }

        case 'delete': {
          const { id } = args;
          if (!id) return createErrorResponse('id is required for action=delete');
          const all = await loadAllRecords();
          if (!all[id]) return createErrorResponse(`userscript not found: ${id}`);
          delete all[id];
          await saveAllRecords(all);
          return ok({ message: `Deleted userscript ${id}`, id });
        }

        case 'enable':
        case 'disable': {
          const { id } = args;
          if (!id) return createErrorResponse(`id is required for action=${action}`);
          const all = await loadAllRecords();
          const rec = all[id];
          if (!rec) return createErrorResponse(`userscript not found: ${id}`);
          rec.enabled = action === 'enable';
          rec.updatedAt = now();
          await saveAllRecords(all);

          // Re-register through the same path so the toggle takes effect.
          // (Global STORAGE_KEYS.USERSCRIPTS_DISABLED is honored inside
          // reinjectForTab, which skips injection when the kill-switch is on.)
          let applied = false;
          try {
            const active = await getActiveTab();
            if (active && active.id) {
              await reinjectForTab(active.id, active.url);
              applied = true;
            }
          } catch (e) {
            console.warn(`UserscriptsMgmtTool: ${action} reinject failed:`, e);
          }

          return ok({ message: `${action}d userscript ${id}`, id, enabled: rec.enabled, applied });
        }

        default:
          return createErrorResponse(`Unknown action: ${action}`);
      }
    } catch (error) {
      if (chrome.runtime.lastError) {
        return createErrorResponse(`Chrome API Error: ${chrome.runtime.lastError.message}`);
      }
      return createErrorResponse(
        `Error in userscripts management (${action}): ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const userscriptsMgmtTool = new UserscriptsMgmtTool();
