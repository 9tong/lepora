const SAFARI_POST_COMPOSITION_WINDOW_MS = 40;

const MODIFIER_KEYS = new Set(['Shift', 'Control', 'Alt', 'Meta', 'CapsLock']);

export function isEnterKey(event: KeyboardEvent): boolean {
  return (
    event.key === 'Enter' ||
    event.code === 'Enter' ||
    event.code === 'NumpadEnter' ||
    event.keyCode === 13
  );
}

export interface ImeCompositionGuard {
  isComposingKeyDown: (event: KeyboardEvent) => boolean;
  isActivelyComposing: (event: KeyboardEvent) => boolean;
  destroy: () => void;
}

/**
 * Tracks IME composition state on an EventTarget and catches both active composition
 * (`event.isComposing`, `compositionstart`..`compositionend`) and WebKit bug 165004's
 * trailing post-`compositionend` Return/Enter (`keyCode === 229` or `event.timeStamp` window).
 */
export function createImeCompositionGuard(target: EventTarget): ImeCompositionGuard {
  let composing = false;
  let pendingCompositionEndAt: number | null = null;
  const keydownDecisions = new WeakMap<KeyboardEvent, boolean>();

  const onCompositionStart = () => {
    composing = true;
    pendingCompositionEndAt = null;
  };

  const onCompositionUpdate = () => {
    composing = true;
  };

  const onCompositionEnd = (event: Event) => {
    composing = false;
    // Always use event.timeStamp rather than Date.now()/performance.now() to avoid
    // main-thread stall drift and handle Safari's inverted timestamp ordering.
    pendingCompositionEndAt = event.timeStamp;
  };

  const onMouseDown = () => {
    pendingCompositionEndAt = null;
  };

  const onFocusLoss = () => {
    composing = false;
    pendingCompositionEndAt = null;
  };

  const evaluateKeyDown = (event: KeyboardEvent): boolean => {
    const cached = keydownDecisions.get(event);
    if (cached !== undefined) {
      return cached;
    }

    const isModifierOnly = MODIFIER_KEYS.has(event.key);
    const byProcessKeyCode = event.keyCode === 229 || event.key === 'Process';

    if (composing && event.isComposing === false && !byProcessKeyCode && !isModifierOnly) {
      composing = false;
    }

    const byNativeFlag = event.isComposing === true || composing;

    let byPostCompositionWindow = false;
    if (pendingCompositionEndAt !== null && !isModifierOnly) {
      byPostCompositionWindow =
        Math.abs(event.timeStamp - pendingCompositionEndAt) < SAFARI_POST_COMPOSITION_WINDOW_MS;
      pendingCompositionEndAt = null;
    }

    const decision = byNativeFlag || byProcessKeyCode || byPostCompositionWindow;
    keydownDecisions.set(event, decision);
    return decision;
  };

  const onKeyDownCapture = (event: Event) => {
    evaluateKeyDown(event as KeyboardEvent);
  };

  target.addEventListener('compositionstart', onCompositionStart, true);
  target.addEventListener('compositionupdate', onCompositionUpdate, true);
  target.addEventListener('compositionend', onCompositionEnd, true);
  target.addEventListener('mousedown', onMouseDown, true);
  target.addEventListener('focusout', onFocusLoss, true);
  target.addEventListener('blur', onFocusLoss, true);
  target.addEventListener('keydown', onKeyDownCapture, true);

  return {
    isComposingKeyDown: evaluateKeyDown,
    isActivelyComposing: (event: KeyboardEvent) => {
      evaluateKeyDown(event);
      return event.isComposing === true || composing;
    },
    destroy: () => {
      target.removeEventListener('compositionstart', onCompositionStart, true);
      target.removeEventListener('compositionupdate', onCompositionUpdate, true);
      target.removeEventListener('compositionend', onCompositionEnd, true);
      target.removeEventListener('mousedown', onMouseDown, true);
      target.removeEventListener('focusout', onFocusLoss, true);
      target.removeEventListener('blur', onFocusLoss, true);
      target.removeEventListener('keydown', onKeyDownCapture, true);
    },
  };
}
