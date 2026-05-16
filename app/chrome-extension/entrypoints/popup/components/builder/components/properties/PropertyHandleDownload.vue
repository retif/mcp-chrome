<template>
  <div class="form-section">
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_download_filenameContains') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.filenameContains"
        :placeholder="getMessage('prop_download_filenamePlaceholder')"
      />
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_download_timeout') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.timeoutMs"
        :placeholder="getMessage('prop_download_timeoutPlaceholder')"
      />
    </div>
    <div class="form-group checkbox-group">
      <label class="checkbox-label"
        ><input type="checkbox" v-model="(node as any).config.waitForComplete" />
        {{ getMessage('prop_download_waitForComplete') }}</label
      >
    </div>
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_download_saveAs') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.saveAs"
        :placeholder="getMessage('prop_download_saveAsPlaceholder')"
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
