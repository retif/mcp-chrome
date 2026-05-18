<template>
  <div class="flex flex-col gap-2">
    <!-- Root override -->
    <div class="flex items-center gap-2">
      <span class="whitespace-nowrap">{{ getMessage('side_cliRootOverride') }}</span>
      <input
        :value="projectRoot"
        class="flex-1 border border-slate-200 rounded px-2 py-1 text-xs bg-white focus:outline-none focus:ring-1 focus:ring-slate-400"
        :placeholder="getMessage('side_cliRootOverridePlaceholder')"
        @input="$emit('update:project-root', ($event.target as HTMLInputElement).value)"
        @change="$emit('save-root')"
      />
      <button
        class="btn-secondary !px-2 !py-1 text-[11px]"
        type="button"
        :disabled="isSavingRoot"
        @click="$emit('save-root')"
      >
        {{ isSavingRoot ? getMessage('side_savingStatus') : getMessage('side_save') }}
      </button>
    </div>

    <!-- CLI & Model selection -->
    <div class="flex items-center gap-2">
      <span class="whitespace-nowrap">{{ getMessage('side_cliLabel') }}</span>
      <select
        :value="selectedCli"
        class="border border-slate-200 rounded px-2 py-1 text-xs bg-white focus:outline-none focus:ring-1 focus:ring-slate-400"
        @change="handleCliChange"
      >
        <option value="">{{ getMessage('side_cliAutoOption') }}</option>
        <option v-for="e in engines" :key="e.name" :value="e.name">
          {{ e.name }}
        </option>
      </select>
      <span class="whitespace-nowrap">{{ getMessage('side_cliModelLabel') }}</span>
      <select
        :value="model"
        class="flex-1 border border-slate-200 rounded px-2 py-1 text-xs bg-white focus:outline-none focus:ring-1 focus:ring-slate-400"
        @change="$emit('update:model', ($event.target as HTMLSelectElement).value)"
      >
        <option value="">{{ getMessage('side_cliModelDefault') }}</option>
        <option v-for="m in availableModels" :key="m.id" :value="m.id">
          {{ m.name }}
        </option>
      </select>
      <!-- CCR option (Claude Code Router) - only shown when Claude CLI is selected -->
      <label
        v-if="showCcrOption"
        class="flex items-center gap-1 whitespace-nowrap cursor-pointer"
        :title="getMessage('side_cliCcrTitle')"
      >
        <input
          type="checkbox"
          :checked="useCcr"
          class="w-3 h-3 rounded border-slate-300 text-blue-600 focus:ring-blue-500"
          @change="$emit('update:use-ccr', ($event.target as HTMLInputElement).checked)"
        />
        <span class="text-[11px] text-slate-600">{{ getMessage('side_cliCcrLabel') }}</span>
      </label>
      <button
        class="btn-secondary !px-2 !py-1 text-[11px]"
        type="button"
        :disabled="!selectedProject || isSavingPreference"
        @click="$emit('save-preference')"
      >
        {{ isSavingPreference ? getMessage('side_savingStatus') : getMessage('side_save') }}
      </button>
    </div>
  </div>
</template>

<script lang="ts" setup>
import { computed } from 'vue';
import type { AgentProject, AgentEngineInfo } from 'chrome-mcp-shared';
import {
  getModelsForCli,
  getDefaultModelForCli,
  type ModelDefinition,
} from '@/common/agent-models';
import { getMessage } from '@/utils/i18n';

const props = defineProps<{
  projectRoot: string;
  selectedCli: string;
  model: string;
  useCcr: boolean;
  engines: AgentEngineInfo[];
  selectedProject: AgentProject | null;
  isSavingRoot: boolean;
  isSavingPreference: boolean;
}>();

const emit = defineEmits<{
  'update:project-root': [value: string];
  'update:selected-cli': [value: string];
  'update:model': [value: string];
  'update:use-ccr': [value: boolean];
  'save-root': [];
  'save-preference': [];
}>();

// Get available models based on selected CLI
const availableModels = computed<ModelDefinition[]>(() => {
  return getModelsForCli(props.selectedCli);
});

// Show CCR option only when Claude CLI is selected
const showCcrOption = computed(() => {
  return props.selectedCli === 'claude';
});

// Handle CLI change - auto-select default model for the CLI
function handleCliChange(event: Event): void {
  const cli = (event.target as HTMLSelectElement).value;
  emit('update:selected-cli', cli);

  // Auto-select default model when CLI changes
  if (cli) {
    const defaultModel = getDefaultModelForCli(cli);
    emit('update:model', defaultModel);
  } else {
    emit('update:model', '');
  }

  // Reset CCR when switching away from Claude
  if (cli !== 'claude') {
    emit('update:use-ccr', false);
  }
}
</script>
