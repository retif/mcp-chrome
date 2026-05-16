<template>
  <div>
    <SelectorEditor :node="node" :allowPick="true" />
    <div class="form-section">
      <div class="form-group">
        <label class="form-label">{{ getMessage('prop_setAttr_name') }}</label>
        <input
          class="form-input"
          v-model="(node as any).config.name"
          :placeholder="getMessage('prop_setAttr_namePlaceholder')"
        />
      </div>
      <div class="form-group">
        <label class="form-label">{{ getMessage('prop_setAttr_value') }}</label>
        <input
          class="form-input"
          v-model="(node as any).config.value"
          :placeholder="getMessage('prop_setAttr_valuePlaceholder')"
        />
      </div>
      <div class="form-group checkbox-group">
        <label class="checkbox-label"
          ><input type="checkbox" v-model="(node as any).config.remove" />
          {{ getMessage('prop_setAttr_remove') }}</label
        >
      </div>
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

<style scoped></style>
