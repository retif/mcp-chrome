import { createErrorResponse, ToolResult } from '@/common/tool-handler';
import { BaseBrowserToolExecutor } from '../base-browser';
import { TOOL_NAMES } from 'chrome-mcp-shared';
import { cdpSessionManager } from '@/utils/cdp-session-manager';

type CspMethod = 'dnr' | 'cdp' | 'auto';

interface CspToolParams {
  action: 'disable' | 'enable' | 'status';
  tabId?: number;
  reload?: boolean;
  method?: CspMethod;
}

// Reserved DNR session-rule id band for this tool. Keeping CSP-toggle rules in
// a dedicated high range avoids colliding with any other session rules and lets
// us reconstruct state after a service-worker restart (the in-memory map is
// volatile but chrome.declarativeNetRequest.getSessionRules() is not).
const RULE_ID_BASE = 9000;

// CDP session owner tag, matching the convention used by other debugger tools
// (network-capture-debugger uses 'network-capture'). The shared manager
// ref-counts attachments per owner so this never collides with chrome_javascript.
const CDP_SESSION_KEY = 'csp';

// tabId -> DNR session ruleId
const tabRuleMap = new Map<number, number>();
// tabIds with an active Page.setBypassCSP bypass (CDP method). This is volatile:
// a service-worker restart detaches the debugger and clears this set, which is
// honest because the bypass itself is gone when the debugger detaches.
const cdpBypassTabs = new Set<number>();
let nextRuleId = RULE_ID_BASE;
let reconciled = false;

const ok = (payload: Record<string, unknown>): ToolResult => ({
  content: [{ type: 'text', text: JSON.stringify({ success: true, ...payload }) }],
  isError: false,
});

/**
 * Tool for toggling Content-Security-Policy enforcement on a single tab.
 *
 * A (re)load is INTRINSIC to both mechanisms: CSP is bound to the document at
 * navigation commit, so neither path retroactively strips it from an
 * already-rendered page — the change applies to the next load (verified
 * empirically). disable/enable reload the tab by default; pass reload:false
 * only when you will navigate the tab yourself next.
 *
 * Two mechanisms:
 * - dnr (default): declarativeNetRequest SESSION rules, scoped per-tab. Strips
 *   CSP *response headers* only (NOT <meta http-equiv> CSP). No debugger
 *   infobar, persists for the browser session.
 * - cdp: CDP Page.setBypassCSP via the shared CDP session manager. Also kills
 *   <meta http-equiv> CSP (dnr can't) — use only when the page enforces CSP
 *   via a <meta> tag. Requires a chrome.debugger attachment (the "being
 *   debugged" infobar); the bypass is ephemeral (lost on SW restart).
 */
class CspTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.CSP;

  /**
   * Rebuild the in-memory tabId->ruleId map from existing session rules after a
   * potential service-worker restart. Only rules in our reserved id band are
   * considered ours; nextRuleId is advanced past the highest seen id.
   */
  private async reconcile(): Promise<void> {
    if (reconciled) return;
    const rules = await chrome.declarativeNetRequest.getSessionRules();
    for (const rule of rules) {
      if (rule.id < RULE_ID_BASE) continue;
      const tabIds = rule.condition?.tabIds;
      if (tabIds && tabIds.length > 0) {
        tabRuleMap.set(tabIds[0], rule.id);
      }
      if (rule.id >= nextRuleId) {
        nextRuleId = rule.id + 1;
      }
    }
    reconciled = true;
  }

  private async resolveTabId(explicit?: number): Promise<number | null> {
    if (typeof explicit === 'number') return explicit;
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    return typeof tab?.id === 'number' ? tab.id : null;
  }

  /**
   * Check whether this manager currently has a CDP attachment on the tab. Used
   * by status to decide cdp state honestly after a service-worker restart: if
   * the in-memory set lost the tab but the debugger is still attached by us, we
   * can still report the bypass; otherwise cdp is genuinely inactive.
   */
  private async isCdpAttachedByUs(tabId: number): Promise<boolean> {
    try {
      const targets = await chrome.debugger.getTargets();
      return targets.some(
        (t) => t.tabId === tabId && t.attached && t.extensionId === chrome.runtime.id,
      );
    } catch {
      return false;
    }
  }

  // --- DNR mechanism (unchanged behavior) ---------------------------------

  private async dnrDisable(tabId: number, reload?: boolean): Promise<ToolResult> {
    const existing = tabRuleMap.get(tabId);
    const ruleId = existing ?? nextRuleId++;
    const rule: chrome.declarativeNetRequest.Rule = {
      id: ruleId,
      priority: 1,
      action: {
        type: chrome.declarativeNetRequest.RuleActionType.MODIFY_HEADERS,
        responseHeaders: [
          {
            header: 'content-security-policy',
            operation: chrome.declarativeNetRequest.HeaderOperation.REMOVE,
          },
          {
            header: 'content-security-policy-report-only',
            operation: chrome.declarativeNetRequest.HeaderOperation.REMOVE,
          },
          {
            header: 'x-webkit-csp',
            operation: chrome.declarativeNetRequest.HeaderOperation.REMOVE,
          },
        ],
      },
      condition: {
        tabIds: [tabId],
        resourceTypes: [
          chrome.declarativeNetRequest.ResourceType.MAIN_FRAME,
          chrome.declarativeNetRequest.ResourceType.SUB_FRAME,
        ],
      },
    };
    await chrome.declarativeNetRequest.updateSessionRules({
      addRules: [rule],
      removeRuleIds: existing !== undefined ? [existing] : [],
    });
    tabRuleMap.set(tabId, ruleId);

    const reloaded = reload !== false;
    if (reloaded) {
      await chrome.tabs.reload(tabId);
    }
    return ok({
      tabId,
      csp: 'disabled',
      method: 'dnr',
      ruleId,
      reloaded,
      note: 'Removes CSP *response headers* for this tab on subsequent loads; CSP delivered via <meta http-equiv> in HTML is NOT affected.',
    });
  }

  private async dnrEnable(tabId: number, reload?: boolean): Promise<ToolResult> {
    const existing = tabRuleMap.get(tabId);
    if (existing !== undefined) {
      await chrome.declarativeNetRequest.updateSessionRules({
        removeRuleIds: [existing],
      });
      tabRuleMap.delete(tabId);
    }
    const reloaded = reload !== false;
    if (reloaded) {
      await chrome.tabs.reload(tabId);
    }
    return ok({ tabId, csp: 'enabled', method: 'dnr', reloaded });
  }

  // --- CDP mechanism (Page.setBypassCSP via shared session manager) -------

  private async cdpDisable(tabId: number, reload?: boolean): Promise<ToolResult> {
    // Attach via the shared manager (ref-counted; won't collide with
    // chrome_javascript's debugger use). If the tab is restricted
    // (chrome://, etc.) or another client owns the debugger, attach throws
    // and the caller decides whether to fall back.
    await cdpSessionManager.attach(tabId, CDP_SESSION_KEY);
    try {
      // Page domain must be enabled before Page.setBypassCSP, matching how
      // other callers send a domain enable through the manager first.
      await cdpSessionManager.sendCommand(tabId, 'Page.enable');
      await cdpSessionManager.sendCommand(tabId, 'Page.setBypassCSP', { enabled: true });
    } catch (error) {
      await cdpSessionManager
        .detach(tabId, CDP_SESSION_KEY)
        .catch((e) => console.warn('CspTool: detach after failed setBypassCSP:', e));
      throw error;
    }
    cdpBypassTabs.add(tabId);
    // setBypassCSP only takes effect for documents committed AFTER it is set,
    // so reload the tab (default) for it to apply to the already-loaded page.
    const reloaded = reload !== false;
    if (reloaded) {
      await chrome.tabs.reload(tabId);
    }
    return ok({
      tabId,
      csp: 'disabled',
      method: 'cdp',
      reloaded,
      note: 'CSP bypass via Chrome DevTools Protocol. Applies on the next document commit, so the tab is reloaded by default (reload:false to suppress if you will navigate it yourself). Also disables <meta http-equiv> CSP (dnr cannot). Requires a debugger attachment (the "being debugged" infobar); the bypass only holds while that debugger session is attached.',
    });
  }

  private async cdpEnable(tabId: number): Promise<ToolResult> {
    const wasActive = cdpBypassTabs.has(tabId);
    if (wasActive || (await this.isCdpAttachedByUs(tabId))) {
      try {
        await cdpSessionManager.sendCommand(tabId, 'Page.setBypassCSP', { enabled: false });
      } catch (e) {
        console.warn('CspTool: Page.setBypassCSP(false) failed (possibly detached):', e);
      }
      // Ref-count release the same way the other tools do; never hard-detach a
      // session another tool may share.
      await cdpSessionManager
        .detach(tabId, CDP_SESSION_KEY)
        .catch((e) => console.warn('CspTool: detach on enable:', e));
    }
    cdpBypassTabs.delete(tabId);
    return ok({ tabId, csp: 'enabled', method: 'cdp', reloaded: false });
  }

  async execute(args: CspToolParams): Promise<ToolResult> {
    const { action, reload } = args;
    const method: CspMethod = args.method ?? 'dnr';

    console.log(`Attempting csp action "${action}" with options:`, args);

    try {
      await this.reconcile();

      const tabId = await this.resolveTabId(args.tabId);
      if (tabId === null) {
        return createErrorResponse(
          'No target tab: tabId omitted and no active tab in the current window.',
        );
      }

      switch (action) {
        case 'disable': {
          if (method === 'dnr') {
            return await this.dnrDisable(tabId, reload);
          }
          if (method === 'cdp') {
            return await this.cdpDisable(tabId, reload);
          }
          // auto: try cdp first (also covers <meta> CSP); if the debugger
          // can't attach to this tab (restricted/chrome:// page, attach
          // conflict, or any CDP error) fall back to dnr.
          try {
            return await this.cdpDisable(tabId, reload);
          } catch (cdpError) {
            console.warn(
              `CspTool: cdp disable failed for tab ${tabId}, falling back to dnr:`,
              cdpError,
            );
            return await this.dnrDisable(tabId, reload);
          }
        }

        case 'enable': {
          if (method === 'dnr') {
            return await this.dnrEnable(tabId, reload);
          }
          if (method === 'cdp') {
            return await this.cdpEnable(tabId);
          }
          // auto: tear down whichever mechanism is actually active for this
          // tab. cdp first (no reload) when a bypass is tracked/attached,
          // otherwise dnr.
          if (cdpBypassTabs.has(tabId) || (await this.isCdpAttachedByUs(tabId))) {
            return await this.cdpEnable(tabId);
          }
          return await this.dnrEnable(tabId, reload);
        }

        case 'status': {
          // CDP state first: the live bypass only holds while a debugger
          // session is attached. After a service-worker restart the set is
          // empty and the debugger has detached, so this honestly reports
          // cdp as inactive unless an attachment by us still exists.
          if (cdpBypassTabs.has(tabId) || (await this.isCdpAttachedByUs(tabId))) {
            return ok({ tabId, csp: 'disabled', method: 'cdp' });
          }

          let ruleId = tabRuleMap.get(tabId);
          if (ruleId === undefined) {
            const rules = await chrome.declarativeNetRequest.getSessionRules();
            const found = rules.find(
              (r) =>
                r.id >= RULE_ID_BASE &&
                r.condition?.tabIds !== undefined &&
                r.condition.tabIds.includes(tabId),
            );
            if (found) {
              ruleId = found.id;
              tabRuleMap.set(tabId, found.id);
            }
          }
          return ok({
            tabId,
            csp: ruleId !== undefined ? 'disabled' : 'enabled',
            method: ruleId !== undefined ? 'dnr' : null,
            ...(ruleId !== undefined ? { ruleId } : {}),
          });
        }

        default:
          return createErrorResponse(`Unknown action: ${action}`);
      }
    } catch (error) {
      if (chrome.runtime.lastError) {
        console.error(`Chrome API Error: ${chrome.runtime.lastError.message}`, error);
        return createErrorResponse(`Chrome API Error: ${chrome.runtime.lastError.message}`);
      }
      console.error(`Error in CspTool.execute (${action}):`, error);
      return createErrorResponse(
        `Error in csp (${action}): ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const cspTool = new CspTool();
