import { STORAGE_KEYS } from '@/common/constants';

/**
 * Shared vector-index stats shape. Used by both `chrome_vector_index`
 * (action=stats) and the `vectorIndex` field of `chrome_extension_status`
 * so the two reports cannot drift.
 */
export interface VectorIndexStats {
  count: number;
  approxSizeBytes: number;
  model: string | null;
  lastUpdated: number | null;
  // Extra context (best-effort; omitted by the augmented status field).
  totalTabs?: number;
  indexedPages?: number;
  isInitialized?: boolean;
  semanticEngineReady?: boolean;
}

/**
 * Best-effort vector-index statistics. Prefers the live ContentIndexer /
 * VectorDatabase singleton (authoritative, never returns raw vectors); falls
 * back to summarizing the persisted VECTOR_INDEX storage value (still without
 * returning the raw vectors). Never throws — returns a zeroed shape on failure.
 */
export async function getVectorIndexStats(): Promise<VectorIndexStats> {
  let count = 0;
  let approxSizeBytes = 0;
  let totalTabs: number | undefined;
  let indexedPages: number | undefined;
  let isInitialized: boolean | undefined;
  let semanticEngineReady: boolean | undefined;
  let derivedFromEngine = false;

  try {
    const { getGlobalContentIndexer } = await import('@/utils/content-indexer');
    const indexer = getGlobalContentIndexer();
    const stats = indexer.getStats() as {
      totalDocuments?: number;
      totalTabs?: number;
      indexSize?: number;
      indexedPages?: number;
      isInitialized?: boolean;
      semanticEngineReady?: boolean;
    };
    if (stats && typeof stats === 'object') {
      count = Number(stats.totalDocuments ?? 0) || 0;
      approxSizeBytes = Number(stats.indexSize ?? 0) || 0;
      totalTabs = Number(stats.totalTabs ?? 0) || 0;
      indexedPages = Number(stats.indexedPages ?? 0) || 0;
      isInitialized = Boolean(stats.isInitialized);
      semanticEngineReady = Boolean(stats.semanticEngineReady);
      derivedFromEngine = true;
    }
  } catch {
    // fall through to storage summary
  }

  let lastUpdated: number | null = null;
  if (!derivedFromEngine) {
    try {
      const raw = (await chrome.storage.local.get([STORAGE_KEYS.VECTOR_INDEX]))[
        STORAGE_KEYS.VECTOR_INDEX
      ] as unknown;
      if (raw && typeof raw === 'object') {
        const obj = raw as Record<string, unknown>;
        const docs =
          (obj.documents as unknown) ?? (obj.entries as unknown) ?? (obj.vectors as unknown);
        if (Array.isArray(docs)) {
          count = docs.length;
        } else if (docs && typeof docs === 'object') {
          count = Object.keys(docs as Record<string, unknown>).length;
        }
        const ts = obj.lastUpdated ?? obj.updatedAt ?? obj.timestamp;
        if (typeof ts === 'number') lastUpdated = ts;
        // Approximate size from the serialized storage value WITHOUT
        // returning the raw vectors to the caller.
        try {
          approxSizeBytes = JSON.stringify(raw).length;
        } catch {
          approxSizeBytes = 0;
        }
      }
    } catch {
      // leave zeros
    }
  }

  let model: string | null = null;
  try {
    const got = await chrome.storage.local.get([STORAGE_KEYS.SEMANTIC_MODEL]);
    const m = got[STORAGE_KEYS.SEMANTIC_MODEL];
    model = typeof m === 'string' && m ? m : null;
  } catch {
    model = null;
  }

  return {
    count,
    approxSizeBytes,
    model,
    lastUpdated,
    totalTabs,
    indexedPages,
    isInitialized,
    semanticEngineReady,
  };
}
