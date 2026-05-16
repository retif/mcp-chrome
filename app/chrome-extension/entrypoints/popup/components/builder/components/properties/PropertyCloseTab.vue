<template>
  <div class="form-section">
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_closeTab_byUrl') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.url"
        :placeholder="getMessage('prop_closeTab_urlPlaceholder')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_closeTab_tabIds') }}</label>
      <textarea class="form-textarea" v-model="tabIdsJson" rows="2" placeholder="[1,2]"></textarea>
    </div>
  </div>
</template>

<script lang="ts" setup>
/* eslint-disable vue/no-mutating-props */
import { computed } from 'vue';
import type { NodeBase } from '@/entrypoints/background/record-replay/types';
import { getMessage } from '@/utils/i18n';

const props = defineProps<{ node: NodeBase }>();

const tabIdsJson = computed({
  get() {
    try {
      const arr = (props.node as any).config?.tabIds;
      return Array.isArray(arr) ? JSON.stringify(arr) : '';
    } catch {
      return '';
    }
  },
  set(v: string) {
    try {
      (props.node as any).config.tabIds = v ? JSON.parse(v) : [];
    } catch {}
  },
});
</script>

<style scoped></style>
