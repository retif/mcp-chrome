import { createErrorResponse, ToolResult } from '@/common/tool-handler';
import { BaseBrowserToolExecutor } from '../base-browser';
import { TOOL_NAMES } from 'chrome-mcp-shared';
import { getVectorIndexStats } from './vector-index-stats';

interface VectorIndexToolParams {
  action: 'stats' | 'clear' | 'rebuild';
}

const ok = (payload: Record<string, unknown>): ToolResult => ({
  content: [{ type: 'text', text: JSON.stringify({ success: true, ...payload }) }],
  isError: false,
});

/**
 * Manage the semantic content vector index: report stats, clear it, or
 * trigger a rebuild. Reuses the live ContentIndexer / VectorDatabase
 * singleton (`getGlobalContentIndexer`) — never raw-pokes the vector storage,
 * and never returns the raw vectors.
 */
class VectorIndexTool extends BaseBrowserToolExecutor {
  name = TOOL_NAMES.BROWSER.VECTOR_INDEX_MGMT;

  async execute(args: VectorIndexToolParams): Promise<ToolResult> {
    const { action } = args;

    try {
      switch (action) {
        case 'stats': {
          const stats = await getVectorIndexStats();
          return ok({ stats });
        }

        case 'clear': {
          const { getGlobalContentIndexer } = await import('@/utils/content-indexer');
          const indexer = getGlobalContentIndexer();
          await indexer.clearAllIndexes();
          const stats = await getVectorIndexStats();
          return ok({ message: 'Vector index cleared', stats });
        }

        case 'rebuild': {
          const { getGlobalContentIndexer } = await import('@/utils/content-indexer');
          const indexer = getGlobalContentIndexer();
          // reinitialize() is the indexer's rebuild path (cleanup + fresh
          // engine + re-init). It can be long-running, so kick it off and
          // return immediately rather than awaiting.
          void indexer.reinitialize().catch((e) => {
            console.error('VectorIndexTool: rebuild (reinitialize) failed:', e);
          });
          return ok({ started: true, message: 'Vector index rebuild started' });
        }

        default:
          return createErrorResponse(`Unknown action: ${action}`);
      }
    } catch (error) {
      if (chrome.runtime.lastError) {
        return createErrorResponse(`Chrome API Error: ${chrome.runtime.lastError.message}`);
      }
      return createErrorResponse(
        `Error in vector index (${action}): ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}

export const vectorIndexTool = new VectorIndexTool();
