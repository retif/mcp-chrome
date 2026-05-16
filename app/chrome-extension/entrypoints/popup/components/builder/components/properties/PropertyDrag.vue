<template>
  <div>
    <SelectorEditor
      :node="node"
      :allowPick="true"
      :title="getMessage('prop_drag_startSelector')"
      targetKey="start"
    />
    <SelectorEditor
      :node="node"
      :allowPick="true"
      :title="getMessage('prop_drag_endSelector')"
      targetKey="end"
    />
    <div class="hint">
      <small>{{ getMessage('prop_drag_pathHint') }}</small>
    </div>
  </div>
</template>

<script lang="ts" setup>
/* eslint-disable vue/no-mutating-props */
import type { NodeBase } from '@/entrypoints/background/record-replay/types';
import SelectorEditor from './SelectorEditor.vue';
import { getMessage } from '@/utils/i18n';

defineProps<{ node: NodeBase }>();
</script>

<style scoped>
.hint {
  color: #64748b;
  margin-top: 8px;
}
</style>
