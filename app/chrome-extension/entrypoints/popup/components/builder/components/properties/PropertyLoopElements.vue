<template>
  <div class="form-section">
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_loop_elementSelector') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.selector"
        :placeholder="getMessage('prop_loop_cssSelector')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_loop_listVarName') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.saveAs"
        :placeholder="getMessage('prop_loop_defaultElements')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_loop_itemVarName') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.itemVar"
        :placeholder="getMessage('prop_loop_defaultItem')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_loop_subflowId') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.subflowId"
        :placeholder="getMessage('prop_loop_subflowPlaceholder')"
      />
      <button class="btn-sm" style="margin-top: 8px" @click="onCreateSubflow">{{
        getMessage('prop_loop_newSubflow')
      }}</button>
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
  const id = prompt(getMessage('prop_loop_promptSubflowId'));
  if (!id) return;
  emit('create-subflow', id);
  const n = props.node as any;
  if (n && n.config) n.config.subflowId = id;
}
</script>

<style scoped></style>
