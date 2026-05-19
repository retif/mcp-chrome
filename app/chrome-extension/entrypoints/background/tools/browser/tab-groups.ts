import { createErrorResponse, ToolResult } from '@/common/tool-handler';
import { BaseBrowserToolExecutor } from '../base-browser';
import { TOOL_NAMES } from 'chrome-mcp-shared';

// @types/chrome in this toolchain exposes the color as a string literal union
// on UpdateProperties but does not export a named `ColorEnum`, so mirror it.
type TabGroupColor =
  | 'grey'
  | 'blue'
  | 'red'
  | 'yellow'
  | 'green'
  | 'pink'
  | 'purple'
  | 'cyan'
  | 'orange';

interface TabGroupsToolParams {
  action: 'create' | 'update' | 'ungroup' | 'list' | 'move';
  tabIds?: number[];
  groupId?: number;
  title?: string;
  color?: TabGroupColor;
  collapsed?: boolean;
  windowId?: number;
  index?: number;
}

const ok = (payload: Record<string, unknown>): ToolResult => ({
  content: [{ type: 'text', text: JSON.stringify({ success: true, ...payload }) }],
  isError: false,
});

/**
 * Tool for managing Chrome tab groups (create / update / ungroup / list / move)
 */
class TabGroupsTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.TAB_GROUPS;

  async execute(args: TabGroupsToolParams): Promise<ToolResult> {
    const { action } = args;

    console.log(`Attempting tab-groups action "${action}" with options:`, args);

    try {
      switch (action) {
        case 'create': {
          const { tabIds, groupId, windowId, title, color, collapsed } = args;
          if (!tabIds || tabIds.length === 0) {
            return createErrorResponse('tabIds is required for action=create');
          }
          const opts: chrome.tabs.GroupOptions = { tabIds };
          if (typeof groupId === 'number') {
            opts.groupId = groupId;
          } else if (typeof windowId === 'number') {
            opts.createProperties = { windowId };
          }
          const gid = await chrome.tabs.group(opts);

          const patch: chrome.tabGroups.UpdateProperties = {};
          if (typeof title === 'string') patch.title = title;
          if (typeof color === 'string') patch.color = color;
          if (typeof collapsed === 'boolean') patch.collapsed = collapsed;
          if (Object.keys(patch).length > 0) {
            await chrome.tabGroups.update(gid, patch);
          }

          const group = await chrome.tabGroups.get(gid);
          return ok({ message: `Grouped ${tabIds.length} tab(s)`, group });
        }

        case 'update': {
          const { groupId, title, color, collapsed } = args;
          if (typeof groupId !== 'number') {
            return createErrorResponse('groupId is required for action=update');
          }
          const patch: chrome.tabGroups.UpdateProperties = {};
          if (typeof title === 'string') patch.title = title;
          if (typeof color === 'string') patch.color = color;
          if (typeof collapsed === 'boolean') patch.collapsed = collapsed;
          if (Object.keys(patch).length === 0) {
            return createErrorResponse(
              'Provide at least one of title/color/collapsed for action=update',
            );
          }
          const group = await chrome.tabGroups.update(groupId, patch);
          return ok({ message: `Updated group ${groupId}`, group });
        }

        case 'ungroup': {
          const { tabIds } = args;
          if (!tabIds || tabIds.length === 0) {
            return createErrorResponse('tabIds is required for action=ungroup');
          }
          await chrome.tabs.ungroup(tabIds);
          return ok({ message: `Ungrouped ${tabIds.length} tab(s)`, tabIds });
        }

        case 'move': {
          const { groupId, windowId, index = -1 } = args;
          if (typeof groupId !== 'number') {
            return createErrorResponse('groupId is required for action=move');
          }
          const moveProps: chrome.tabGroups.MoveProperties = { index };
          if (typeof windowId === 'number') {
            moveProps.windowId = windowId;
          }
          const group = await chrome.tabGroups.move(groupId, moveProps);
          return ok({ message: `Moved group ${groupId}`, group });
        }

        case 'list': {
          const queryInfo: chrome.tabGroups.QueryInfo = {};
          if (typeof args.windowId === 'number') {
            queryInfo.windowId = args.windowId;
          }
          const groups = await chrome.tabGroups.query(queryInfo);
          return ok({ count: groups.length, groups });
        }

        default:
          return createErrorResponse(`Unknown action: ${action}`);
      }
    } catch (error) {
      if (chrome.runtime.lastError) {
        console.error(`Chrome API Error: ${chrome.runtime.lastError.message}`, error);
        return createErrorResponse(`Chrome API Error: ${chrome.runtime.lastError.message}`);
      }
      console.error(`Error in TabGroupsTool.execute (${action}):`, error);
      return createErrorResponse(
        `Error in tab groups (${action}): ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const tabGroupsTool = new TabGroupsTool();
