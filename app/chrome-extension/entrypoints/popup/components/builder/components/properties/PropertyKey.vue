<template>
  <div class="form-section">
    <div class="form-group">
      <label class="form-label">{{ getMessage('prop_key_keySequence') }}</label>
      <input
        class="form-input"
        v-model="(node as any).config.keys"
        :placeholder="getMessage('prop_key_keysPlaceholder')"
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
