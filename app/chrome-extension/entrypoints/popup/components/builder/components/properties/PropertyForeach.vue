<template>
  <div class="form-section">
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_foreach_listVar') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.listVar"
        placeholder="workflow.list"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_foreach_itemVar') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.itemVar"
        :placeholder="getMessage('prop_foreach_itemVarPlaceholder')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_foreach_subflowId') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.subflowId"
        :placeholder="getMessage('prop_foreach_subflowPlaceholder')"
      />
      <button class="btn-sm" style="margin-top: 8px" @click="onCreateSubflow">
        {{ getMessage('prop_foreach_newSubflow') }}
      </button>
    </div>
  </div>
</template>

<script lang="ts" setup>
/* eslint-disable vue/no-mutating-props */
import type { NodeBase } from '@/entrypoints/background/record-replay/types';
import { getMessage } from '@/utils/i18n';

const props = defineProps<{ node: NodeBase }>();
const emit = defineEmits<{ (e: 'create-subflow', id: string): void }>();

function onCreateSubflow() {
  const id = prompt(getMessage('prop_foreach_promptSubflowId'));
  if (!id) return;
  emit('create-subflow', id);
  const n = props.node as any;
  if (n && n.config) n.config.subflowId = id;
}
</script>

<style scoped></style>
