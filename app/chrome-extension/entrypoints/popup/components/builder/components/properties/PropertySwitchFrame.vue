<template>
  <div class="form-section">
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_switchFrame_urlContainsLabel') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.frame.urlContains"
        :placeholder="getMessage('prop_switchFrame_urlContainsPlaceholder')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_switchFrame_indexLabel') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.frame.index"
        :placeholder="getMessage('prop_switchFrame_indexPlaceholder')"
      />
    </div>
    <div class="text-xs text-slate-500" style="padding: 0 20px">{{
      getMessage('prop_switchFrame_hint')
    }}</div>
  </div>
</template>

<script lang="ts" setup>
/* eslint-disable vue/no-mutating-props */
import type { NodeBase } from '@/entrypoints/background/record-replay/types';
import { getMessage } from '@/utils/i18n';
defineProps<{ node: NodeBase }>();
</script>

<style scoped></style>
