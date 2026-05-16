/**
 * Random loading text
 * Used by the TimelineStatusStep component to show fun waiting messages
 */

import { getMessage } from '@/utils/i18n';

const loadingTextKeys = [
  // Must-have memes
  'side_loadingShouldBeCalm',
  'side_loadingNowFrantic',
  'side_loadingDontRush',
  'side_loadingPaddling',
  'side_loadingLetBulletFly',
  'side_loadingHandcrafting',
  'side_loadingMonstersGathering',
  'side_loadingDontPush',
  'side_loadingSweatingThinking',
  'side_loadingCpuBurning',
  // Everyday life
  'side_loadingSlowRoast',
  'side_loadingFlippingPancake',
  'side_loadingToastMyself',
  'side_loadingInspirationOven',
  'side_loadingLetAnswerSteep',
  'side_loadingEmotionalValue',
  'side_loadingWeavingSweater',
  // Wild imagination
  'side_loadingNeuronsDancing',
  'side_loadingOwlThinking',
  'side_loadingColoringAnswer',
  'side_loadingFlippingKnowledge',
  'side_loadingBrainCircus',
  'side_loadingPinchingBits',
  'side_loadingBigMove',
  'side_loadingWipingMagnifier',
  'side_loadingAbsurdRequest',
  // Fantasy
  'side_loadingCastingSpell',
  'side_loadingWakingSilicon',
  'side_loadingCyberWisdom',
  'side_loadingDeducing',
  'side_loadingKnowledgeBlackHole',
  'side_loadingParsingIntent',
  'side_loadingCrystalBall',
  // Workplace
  'side_loadingFasterThanReporter',
  'side_loadingManagerOnline',
  'side_loadingRushingOver',
  'side_loadingMovingKnowledge',
  'side_loadingLastPuzzlePiece',
  'side_loadingAnswerWrapping',
  'side_loadingLaunchCountdown',
  'side_loadingTargetLocking',
];

/**
 * Get a random loading text
 */
export function getRandomLoadingText(): string {
  const key = loadingTextKeys[Math.floor(Math.random() * loadingTextKeys.length)];
  return getMessage(key);
}
