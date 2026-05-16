<template>
  <div class="form-section">
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_extract_selector') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.selector"
        :placeholder="getMessage('prop_extract_selectorPlaceholder')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_extract_attr') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.attr"
        :placeholder="getMessage('prop_extract_attrPlaceholder')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_extract_customJs') }}</label>
      <textarea
        class="form-textarea"
        v-model="(node as any).config.js"
        rows="3"
        placeholder="return document.title"
      ></textarea>
    </div>
    <div class="form-group" :class="{ invalid: !(node as any).config?.saveAs }">
      <label class="form-label">{{ getMessage('prop_extract_saveAs') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.saveAs"
        :placeholder="getMessage('prop_extract_varNamePlaceholder')"
      />
    </div>
  </div>
</template>

<script lang="ts" setup>
/* eslint-disable vue/no-mutating-props */
import type { NodeBase } from '@/entrypoints/background/record-replay/types';
import { getMessage } from '@/utils/i18n';
defineProps<{ node: NodeBase }>();
</script>

<style scoped></style>
