<template>
  <div class="flex flex-col gap-2">
    <!-- Project name input -->
    <div class="flex items-center gap-2">
      <span class="whitespace-nowrap w-12">{{ getMessage('side_pcfNameLabel') }}</span>
      <input
        :value="name"
        class="flex-1 border border-slate-200 rounded px-2 py-1 text-xs bg-white focus:outline-none focus:ring-1 focus:ring-slate-400"
        :placeholder="getMessage('side_pcfNamePlaceholder')"
        @input="handleNameInput"
      />
    </div>

    <!-- Root path selection -->
    <div class="flex items-center gap-2">
      <span class="whitespace-nowrap w-12">{{ getMessage('side_pcfRootLabel') }}</span>
      <input
        :value="rootPath"
        readonly
        class="flex-1 border border-slate-200 rounded px-2 py-1 text-xs bg-slate-50 text-slate-600 focus:outline-none cursor-default"
        :placeholder="
          isLoadingDefault ? getMessage('side_pcfLoading') : getMessage('side_pcfSelectDirectory')
        "
      />
      <button
        class="btn-secondary !px-2 !py-1 text-[11px] whitespace-nowrap"
        type="button"
        :disabled="isPicking"
        :title="getMessage('side_pcfUseDefaultTitle')"
        @click="$emit('use-default')"
      >
        {{ getMessage('side_pcfDefault') }}
      </button>
      <button
        class="btn-secondary !px-2 !py-1 text-[11px] whitespace-nowrap"
        type="button"
        :disabled="isPicking"
        :title="getMessage('side_pcfPickerTitle')"
        @click="$emit('pick-directory')"
      >
        {{ isPicking ? '...' : getMessage('side_pcfBrowse') }}
      </button>
      <button
        class="btn-primary !px-2 !py-1 text-[11px]"
        type="button"
        :disabled="isCreating || !canCreate"
        @click="$emit('create')"
      >
        {{ isCreating ? getMessage('side_pcfCreating') : getMessage('side_pcfCreate') }}
      </button>
    </div>

    <!-- Error message -->
    <div v-if="error" class="text-[11px] text-red-600">
      {{ error }}
    </div>
  </div>
</template>

<script lang="ts" setup>
import { getMessage } from '@/utils/i18n';

defineProps<{
  name: string;
  rootPath: string;
  isCreating: boolean;
  isPicking: boolean;
  isLoadingDefault: boolean;
  canCreate: boolean;
  error: string | null;
}>();

const emit = defineEmits<{
  'update:name': [value: string];
  'update:root-path': [value: string];
  'use-default': [];
  'pick-directory': [];
  create: [];
}>();

function handleNameInput(event: Event): void {
  const value = (event.target as HTMLInputElement).value;
  emit('update:name', value);
}
</script>
