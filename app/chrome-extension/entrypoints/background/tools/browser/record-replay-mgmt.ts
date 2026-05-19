import { createErrorResponse, ToolResult } from '@/common/tool-handler';
import { BaseBrowserToolExecutor } from '../base-browser';
import { TOOL_NAMES } from 'chrome-mcp-shared';
import {
  listFlows,
  getFlow,
  deleteFlow,
  listPublished,
  unpublishFlow,
  listSchedules,
  removeSchedule,
  listRuns,
  toSlug,
} from '../../record-replay/flow-store';
import { listTriggers, deleteTrigger } from '../../record-replay/trigger-store';

interface RrToolParams {
  action: 'list' | 'get' | 'delete' | 'runs';
  id?: string;
  slug?: string;
  limit?: number;
}

const ok = (payload: Record<string, unknown>): ToolResult => ({
  content: [{ type: 'text', text: JSON.stringify({ success: true, ...payload }) }],
  isError: false,
});

/**
 * Record/Replay MANAGEMENT (read-mostly). Reuses the rr repository helpers in
 * record-replay/flow-store + trigger-store; NEVER touches RR_RECORDING_STATE
 * (the resume-across-SW-restart coherence guard) and exposes no generic set.
 */
class RrTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.RR_MGMT;

  async execute(args: RrToolParams): Promise<ToolResult> {
    const { action } = args;

    try {
      switch (action) {
        case 'list': {
          const [flows, published, schedules, triggers] = await Promise.all([
            listFlows(),
            listPublished(),
            listSchedules(),
            listTriggers(),
          ]);
          const publishedIds = new Set(published.map((p) => p.id));
          const flowSummaries = flows.map((f) => ({
            id: f.id,
            name: f.name,
            slug: toSlug(f.name) || f.id,
            version: f.version,
            stepCount: Array.isArray(f.nodes)
              ? f.nodes.length
              : Array.isArray(f.steps)
                ? f.steps.length
                : 0,
            published: publishedIds.has(f.id),
          }));
          return ok({
            flows: flowSummaries,
            published: published.map((p) => ({
              id: p.id,
              slug: p.slug,
              name: p.name,
              version: p.version,
            })),
            schedules: schedules.map((s) => ({
              id: s.id,
              flowId: s.flowId,
              type: s.type,
              enabled: s.enabled,
              when: s.when,
            })),
            triggers: triggers.map((t) => ({
              id: t.id,
              type: t.type,
              flowId: t.flowId,
              enabled: t.enabled,
            })),
          });
        }

        case 'get': {
          const { id, slug } = args;
          if (!id && !slug) {
            return createErrorResponse('id or slug is required for action=get');
          }
          let flow = id ? await getFlow(id) : undefined;
          if (!flow && slug) {
            const flows = await listFlows();
            flow = flows.find((f) => (toSlug(f.name) || f.id) === slug);
          }
          if (!flow) {
            return createErrorResponse(`Flow not found: ${id || slug}`);
          }
          return ok({ flow });
        }

        case 'delete': {
          const { id } = args;
          if (!id) {
            return createErrorResponse('id is required for action=delete');
          }
          const flow = await getFlow(id);
          if (!flow) {
            return createErrorResponse(`Flow not found: ${id}`);
          }
          // Delete the flow, then keep published/schedules coherent.
          await deleteFlow(id);
          let unpublished = false;
          try {
            await unpublishFlow(id);
            unpublished = true;
          } catch {
            unpublished = false;
          }
          let removedSchedules = 0;
          try {
            const schedules = await listSchedules();
            for (const s of schedules.filter((x) => x.flowId === id)) {
              await removeSchedule(s.id);
              removedSchedules += 1;
            }
          } catch {
            // best-effort coherence cleanup
          }
          let removedTriggers = 0;
          try {
            const triggers = await listTriggers();
            for (const t of triggers.filter((x) => x.flowId === id)) {
              await deleteTrigger(t.id);
              removedTriggers += 1;
            }
          } catch {
            // best-effort coherence cleanup
          }
          return ok({
            message: `Deleted flow ${id}`,
            id,
            unpublished,
            removedSchedules,
            removedTriggers,
          });
        }

        case 'runs': {
          const { id, limit } = args;
          const max = typeof limit === 'number' && limit > 0 ? limit : 20;
          let runs = await listRuns();
          if (id) {
            runs = runs.filter((r) => r.flowId === id);
          }
          runs.sort((a, b) => new Date(b.startedAt).getTime() - new Date(a.startedAt).getTime());
          const summaries = runs.slice(0, max).map((r) => ({
            id: r.id,
            flowId: r.flowId,
            startedAt: r.startedAt,
            finishedAt: r.finishedAt,
            success: r.success,
            stepCount: Array.isArray(r.entries) ? r.entries.length : 0,
          }));
          return ok({ count: summaries.length, runs: summaries });
        }

        default:
          return createErrorResponse(`Unknown action: ${action}`);
      }
    } catch (error) {
      if (chrome.runtime.lastError) {
        return createErrorResponse(`Chrome API Error: ${chrome.runtime.lastError.message}`);
      }
      return createErrorResponse(
        `Error in record/replay management (${action}): ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const rrMgmtTool = new RrTool();
