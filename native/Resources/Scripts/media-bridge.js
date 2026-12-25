(() => {
  'use strict';

  const BRIDGE_SYMBOL = '__sequoiaMediaBridgeControl';
  if (Object.prototype.hasOwnProperty.call(globalThis, BRIDGE_SYMBOL)) {
    return;
  }

  const HANDLER_NAME = 'sequoiaMedia';
  const PROGRESS_THROTTLE_MS = 1000;
  const MAX_TITLE_LENGTH = 240;
  const FLOATING_STYLE_ID = 'sequoia-floating-video-style';
  const FLOATING_TARGET_ATTR = 'data-sequoia-floating-target';
  const FLOATING_ANCESTOR_ATTR = 'data-sequoia-floating-ancestor';
  const FLOATING_ACTIVE_CLASS = 'sequoia-floating-active';

  let documentGeneration = 1;
  let hasUserInteraction = false;
  let activeMediaElement = null;
  let lastProgressSentAt = 0;
  let lastPostedSignature = null;
  let hasReportedActiveMedia = false;

  // Reversible floating cinema presentation state (closure-only, never leaked to page globals).
  let isFloatingPresentationActive = false;
  let floatingTargetElement = null;
  let floatingTargetPreviousInlineStyle = null;
  let savedScrollX = 0;
  let savedScrollY = 0;
  let hasSavedScroll = false;
  let pendingSpaTimer = null;

  function getMessageHandler() {
    const wk = globalThis.webkit;
    const handlers = wk && wk.messageHandlers;
    const handler = handlers && handlers[HANDLER_NAME];
    return handler && typeof handler.postMessage === 'function' ? handler : null;
  }

  function postPayload(payload) {
    const handler = getMessageHandler();
    if (!handler) {
      return;
    }
    try {
      handler.postMessage(payload);
    } catch {
      // Ignore postMessage failures when the page is tearing down.
    }
  }

  function clampNumber(value, min, max) {
    if (typeof value !== 'number' || !Number.isFinite(value)) {
      return min;
    }
    return Math.min(max, Math.max(min, value));
  }

  function sanitizeTitle(raw) {
    if (typeof raw !== 'string') {
      return '';
    }
    const normalized = raw.replace(/\s+/g, ' ').trim();
    if (normalized.length <= MAX_TITLE_LENGTH) {
      return normalized;
    }
    return normalized.slice(0, MAX_TITLE_LENGTH);
  }

  function resolveMediaTitle(el) {
    try {
      const msTitle =
        navigator &&
        navigator.mediaSession &&
        navigator.mediaSession.metadata &&
        navigator.mediaSession.metadata.title;
      const cleanSessionTitle = sanitizeTitle(msTitle);
      if (cleanSessionTitle.length > 0) {
        return cleanSessionTitle;
      }
    } catch {
      // Ignore restricted mediaSession access.
    }

    const docTitle = sanitizeTitle(document.title || '');
    if (docTitle.length > 0) {
      return docTitle;
    }

    if (el) {
      const attrTitle = sanitizeTitle(el.getAttribute('title') || el.getAttribute('aria-label') || '');
      if (attrTitle.length > 0) {
        return attrTitle;
      }
    }

    return sanitizeTitle(location.hostname || 'Web Media') || 'Web Media';
  }

  function isMediaElement(node) {
    if (!node || typeof node !== 'object') {
      return false;
    }
    const tag = node.tagName;
    return tag === 'VIDEO' || tag === 'AUDIO';
  }

  function hasUsableSource(el) {
    if (!el || !el.isConnected) {
      return false;
    }
    if (typeof el.currentSrc === 'string' && el.currentSrc.length > 0) {
      return true;
    }
    if (typeof el.src === 'string' && el.src.length > 0) {
      return true;
    }
    if (el.srcObject != null) {
      return true;
    }
    return el.readyState > 0;
  }

  function isYouTubeHost() {
    const host = (location && location.hostname) || '';
    return host === 'youtube.com' || host.endsWith('.youtube.com') || host === 'youtu.be';
  }

  function isYouTubePreviewVideo(el) {
    if (!el || el.tagName !== 'VIDEO' || !isYouTubeHost()) {
      return false;
    }
    try {
      if (typeof el.closest === 'function') {
        if (
          el.closest(
            'ytd-moving-thumbnail-renderer, #inline-preview-player, ytd-video-preview, ytd-thumbnail-overlay-inline-unplayable-renderer'
          )
        ) {
          return true;
        }
      }
    } catch {
      // Ignore selector errors.
    }
    return false;
  }

  function isYouTubePrimaryVideo(el) {
    if (!el || el.tagName !== 'VIDEO' || !isYouTubeHost()) {
      return false;
    }
    if (isYouTubePreviewVideo(el)) {
      return false;
    }
    try {
      if (typeof el.matches === 'function' && el.matches('#movie_player video.html5-main-video')) {
        return true;
      }
      if (typeof el.closest === 'function' && el.closest('#movie_player, ytd-player')) {
        return true;
      }
    } catch {
      // Ignore selector errors.
    }
    return false;
  }

  function hasYouTubeLiveBadge() {
    if (!isYouTubeHost()) {
      return false;
    }
    try {
      const player = document.querySelector('#movie_player, .html5-video-player');
      if (player && player.classList.contains('ytp-live')) {
        return true;
      }
      const badge = document.querySelector('.ytp-live-badge');
      if (badge && badge.offsetParent !== null) {
        return true;
      }
    } catch {
      // Ignore selector issues.
    }
    return false;
  }

  function isLiveMedia(el) {
    if (!el) {
      return false;
    }
    const dur = el.duration;
    if (dur === Infinity) {
      return true;
    }
    if (el.readyState >= 1 && !Number.isFinite(dur) && !Number.isNaN(dur)) {
      return true;
    }
    if (el.tagName === 'VIDEO' && hasYouTubeLiveBadge()) {
      return true;
    }
    return false;
  }

  function isDecorativeHiddenElement(el) {
    try {
      if (el.getAttribute('aria-hidden') === 'true') {
        return true;
      }
      if (typeof el.closest === 'function' && el.closest('[aria-hidden="true"]')) {
        return true;
      }
    } catch {
      // Ignore selector failures.
    }
    return false;
  }

  function isSystemPiPForElement(el) {
    if (!el || el.tagName !== 'VIDEO') {
      return false;
    }
    try {
      if (document.pictureInPictureElement === el) {
        return true;
      }
      if (el.webkitPresentationMode === 'picture-in-picture') {
        return true;
      }
    } catch {
      // Ignore PiP property access errors.
    }
    return false;
  }

  function measureMediaElement(el) {
    const isVideo = el.tagName === 'VIDEO';
    let rectWidth = 0;
    let rectHeight = 0;
    if (isVideo) {
      try {
        const rect = el.getBoundingClientRect();
        rectWidth = Number.isFinite(rect.width) ? rect.width : 0;
        rectHeight = Number.isFinite(rect.height) ? rect.height : 0;
      } catch {
        rectWidth = 0;
        rectHeight = 0;
      }
    }

    const naturalWidth = isVideo && Number.isFinite(el.videoWidth) ? el.videoWidth : 0;
    const naturalHeight = isVideo && Number.isFinite(el.videoHeight) ? el.videoHeight : 0;
    const videoWidth = Math.max(0, Math.round(naturalWidth > 0 ? naturalWidth : rectWidth));
    const videoHeight = Math.max(0, Math.round(naturalHeight > 0 ? naturalHeight : rectHeight));

    const meetsNaturalSize = naturalWidth >= 160 && naturalHeight >= 90;
    const meetsRenderedSize = rectWidth >= 160 && rectHeight >= 90;
    const meetsVideoSize = isVideo && (meetsNaturalSize || meetsRenderedSize);

    const isPlaying = !el.paused && !el.ended;
    const hasCurrentData = el.readyState >= 2;
    const isAudible = !el.muted && el.volume > 0;
    const isSystemPiP = isSystemPiPForElement(el);
    const isYTPrimary = isYouTubePrimaryVideo(el);
    const isYTPreview = isYouTubePreviewVideo(el);
    const isAriaHidden = isDecorativeHiddenElement(el);
    const isExplicitTestPlay = Boolean(
      isVideo &&
        !el.autoplay &&
        !el.loop &&
        (el.controls || (el.dataset && el.dataset.sequoiaTestPlay === '1'))
    );

    const isMutedAutoplayPreview =
      isVideo &&
      el.muted === true &&
      !isYTPrimary &&
      !hasUserInteraction &&
      (el.autoplay || el.loop || !isExplicitTestPlay);

    const isDecorativeBackground = isAriaHidden || isYTPreview || isMutedAutoplayPreview;

    // Strict Phase 5.1 primary video eligibility criteria:
    // - <video> actively playing with readyState >= 2
    // - Non-decorative size (>= 160x90 natural or rendered)
    // - Not already in macOS system Picture-in-Picture
    // - Not a muted autoplay background preview, aria-hidden loop, or YouTube hover preview
    const isPrimaryCandidate = Boolean(
      isVideo &&
        isPlaying &&
        hasCurrentData &&
        meetsVideoSize &&
        hasUsableSource(el) &&
        !isSystemPiP &&
        !isDecorativeBackground
    );

    const area = Math.min(videoWidth * videoHeight, 1920 * 1080);

    let score = 0;
    if (isPlaying) score += 1000;
    if (hasCurrentData) score += 150;
    if (isVideo) score += 200;
    if (meetsVideoSize) score += 320;
    if (isAudible) score += 480;
    if (isYTPrimary) score += 900;
    if (isPrimaryCandidate) score += 600;
    if (isYTPreview) score -= 1400;
    if (isAriaHidden) score -= 1000;
    if (isMutedAutoplayPreview) score -= 850;
    if (el === activeMediaElement) score += 75;
    if (isSystemPiP) score += 400;
    score += Math.round(area / 4096);

    return {
      el,
      isVideo,
      isPlaying,
      isAudible,
      videoWidth,
      videoHeight,
      meetsVideoSize,
      isSystemPiP,
      isYTPrimary,
      isYTPreview,
      isDecorativeBackground,
      isPrimaryCandidate,
      score,
    };
  }

  function selectPrimaryMediaElement(preferredEl) {
    let nodes;
    try {
      nodes = document.querySelectorAll('video, audio');
    } catch {
      nodes = [];
    }

    let best = null;
    for (let i = 0; i < nodes.length; i += 1) {
      const candidate = nodes[i];
      if (!hasUsableSource(candidate)) {
        continue;
      }
      const metrics = measureMediaElement(candidate);
      if (candidate === preferredEl && metrics.isPlaying && !metrics.isYTPreview) {
        metrics.score += 120;
      }
      if (!best || metrics.score > best.score) {
        best = metrics;
      }
    }

    if (best) {
      return best;
    }

    if (preferredEl && hasUsableSource(preferredEl)) {
      return measureMediaElement(preferredEl);
    }

    if (activeMediaElement && hasUsableSource(activeMediaElement)) {
      return measureMediaElement(activeMediaElement);
    }

    return null;
  }

  function buildStatePayload(metrics) {
    const el = metrics.el;
    const live = isLiveMedia(el);
    const rawDuration = el.duration;
    const duration =
      !live && typeof rawDuration === 'number' && Number.isFinite(rawDuration) && rawDuration > 0
        ? rawDuration
        : null;
    const rawCurrentTime = el.currentTime;
    const currentTime =
      typeof rawCurrentTime === 'number' && Number.isFinite(rawCurrentTime) && rawCurrentTime >= 0
        ? rawCurrentTime
        : 0;
    const volume = clampNumber(el.volume, 0, 1);
    const isMuted = Boolean(el.muted || volume === 0);
    const isPlaying = Boolean(!el.paused && !el.ended);
    const isSystemPiP = metrics.isSystemPiP;
    const isUserInitiated = Boolean(
      hasUserInteraction || (!isMuted && isPlaying) || (metrics.isYTPrimary && isPlaying)
    );
    const canControl = Boolean(
      el.isConnected && typeof el.play === 'function' && typeof el.pause === 'function'
    );

    return {
      type: 'state',
      documentGeneration,
      title: resolveMediaTitle(el),
      isPlaying,
      isMuted,
      volume,
      currentTime,
      duration,
      isLive: live,
      hasVideo: metrics.isVideo,
      videoWidth: metrics.videoWidth,
      videoHeight: metrics.videoHeight,
      isPrimaryCandidate: metrics.isPrimaryCandidate,
      isSystemPiP,
      isUserInitiated,
      canControl,
    };
  }

  function stateSignature(payload, el) {
    const src = (el && (el.currentSrc || el.src || '')) || '';
    return [
      payload.documentGeneration,
      src,
      payload.title,
      payload.isPlaying ? 1 : 0,
      payload.isMuted ? 1 : 0,
      Math.round(payload.volume * 100),
      payload.duration === null ? 'null' : Math.round(payload.duration),
      payload.isLive ? 1 : 0,
      payload.hasVideo ? 1 : 0,
      payload.videoWidth,
      payload.videoHeight,
      payload.isPrimaryCandidate ? 1 : 0,
      payload.isSystemPiP ? 1 : 0,
      payload.isUserInitiated ? 1 : 0,
      payload.canControl ? 1 : 0,
    ].join('|');
  }

  function emitClearedIfNeeded() {
    if (!hasReportedActiveMedia) {
      return;
    }
    hasReportedActiveMedia = false;
    activeMediaElement = null;
    lastPostedSignature = null;
    lastProgressSentAt = 0;
    postPayload({
      type: 'cleared',
      documentGeneration,
    });
  }

  function syncFloatingTargetIfActive(selected) {
    if (!isFloatingPresentationActive || !selected || !selected.isVideo) {
      return;
    }
    const desiredTarget = resolveFloatingContainer(selected.el);
    if (!desiredTarget || !desiredTarget.isConnected) {
      return;
    }
    if (desiredTarget !== floatingTargetElement || !document.getElementById(FLOATING_STYLE_ID)) {
      applyFloatingPresentationDOM(desiredTarget);
    }
  }

  function evaluateAndPost(preferredEl, isProgressOnly) {
    const selected = selectPrimaryMediaElement(preferredEl);
    if (!selected) {
      emitClearedIfNeeded();
      return;
    }

    const previousElement = activeMediaElement;
    activeMediaElement = selected.el;

    // Keep floating cinema presentation attached seamlessly across YouTube SPA/playlist transitions.
    if (isFloatingPresentationActive && (selected.isPrimaryCandidate || selected.isYTPrimary)) {
      syncFloatingTargetIfActive(selected);
    }

    const payload = buildStatePayload(selected);
    const signature = stateSignature(payload, selected.el);
    const now = Date.now();
    const stateChanged = previousElement !== selected.el || signature !== lastPostedSignature;

    if (isProgressOnly && !stateChanged) {
      if (now - lastProgressSentAt < PROGRESS_THROTTLE_MS) {
        return;
      }
    }

    lastPostedSignature = signature;
    lastProgressSentAt = now;
    hasReportedActiveMedia = true;
    postPayload(payload);
  }

  function handleMediaEvent(event) {
    const target = event && event.target;
    if (!isMediaElement(target)) {
      return;
    }

    if (event.type === 'timeupdate') {
      if (activeMediaElement && target !== activeMediaElement && !target.paused) {
        evaluateAndPost(target, false);
        return;
      }
      if (!activeMediaElement || target === activeMediaElement) {
        evaluateAndPost(target, true);
      }
      return;
    }

    if (event.type === 'emptied') {
      if (target === activeMediaElement) {
        evaluateAndPost(null, false);
      }
      return;
    }

    evaluateAndPost(target, false);
  }

  // MARK: - Reversible CSS Cinema Floating Presentation (Phase 5.1)

  function resolveFloatingContainer(videoEl) {
    if (!videoEl || videoEl.tagName !== 'VIDEO') {
      return null;
    }
    try {
      if (isYouTubeHost()) {
        const ytMoviePlayer = videoEl.closest('#movie_player');
        if (ytMoviePlayer) {
          return ytMoviePlayer;
        }
        const ytPlayer = videoEl.closest('.html5-video-player');
        if (ytPlayer) {
          return ytPlayer;
        }
      }
    } catch {
      // Fall back directly to the video element.
    }
    return videoEl;
  }

  function clearFloatingTagsOnly() {
    try {
      if (floatingTargetElement && floatingTargetPreviousInlineStyle !== null) {
        if (floatingTargetPreviousInlineStyle.length > 0) {
          floatingTargetElement.setAttribute('style', floatingTargetPreviousInlineStyle);
        } else {
          floatingTargetElement.removeAttribute('style');
        }
      }
      floatingTargetPreviousInlineStyle = null;

      const markedTargets = document.querySelectorAll(`[${FLOATING_TARGET_ATTR}]`);
      for (let i = 0; i < markedTargets.length; i += 1) {
        markedTargets[i].removeAttribute(FLOATING_TARGET_ATTR);
      }
      const markedAncestors = document.querySelectorAll(`[${FLOATING_ANCESTOR_ATTR}]`);
      for (let i = 0; i < markedAncestors.length; i += 1) {
        markedAncestors[i].removeAttribute(FLOATING_ANCESTOR_ATTR);
      }
    } catch {
      // Ignore cleanup errors during teardown.
    }
    floatingTargetElement = null;
  }

  function ensureFloatingStyleElement() {
    let styleEl = document.getElementById(FLOATING_STYLE_ID);
    if (!styleEl) {
      styleEl = document.createElement('style');
      styleEl.id = FLOATING_STYLE_ID;
      styleEl.textContent = [
        `html.${FLOATING_ACTIVE_CLASS},`,
        `body.${FLOATING_ACTIVE_CLASS} {`,
        '  overflow: hidden !important;',
        '}',
        `html.${FLOATING_ACTIVE_CLASS} [${FLOATING_ANCESTOR_ATTR}="1"] {`,
        '  transform: none !important;',
        '  filter: none !important;',
        '  contain: none !important;',
        '  overflow: visible !important;',
        '  z-index: 2147483639 !important;',
        '}',
        `html.${FLOATING_ACTIVE_CLASS} [${FLOATING_TARGET_ATTR}="1"] {`,
        '  position: fixed !important;',
        '  inset: 0 !important;',
        '  width: 100vw !important;',
        '  height: 100vh !important;',
        '  max-width: 100vw !important;',
        '  max-height: 100vh !important;',
        '  z-index: 2147483640 !important;',
        '  background: #000 !important;',
        '  margin: 0 !important;',
        '  object-fit: contain !important;',
        '}',
        `html.${FLOATING_ACTIVE_CLASS} [${FLOATING_TARGET_ATTR}="1"] video {`,
        '  width: 100% !important;',
        '  height: 100% !important;',
        '  object-fit: contain !important;',
        '}',
      ].join('\n');
      (document.head || document.documentElement).appendChild(styleEl);
    }
    return styleEl;
  }

  function applyFloatingPresentationDOM(target) {
    clearFloatingTagsOnly();
    ensureFloatingStyleElement();

    floatingTargetElement = target;
    floatingTargetPreviousInlineStyle = target.getAttribute('style') || '';
    target.setAttribute(FLOATING_TARGET_ATTR, '1');

    let cursor = target.parentElement;
    while (cursor && cursor !== document.documentElement) {
      cursor.setAttribute(FLOATING_ANCESTOR_ATTR, '1');
      cursor = cursor.parentElement;
    }

    if (document.documentElement) {
      document.documentElement.classList.add(FLOATING_ACTIVE_CLASS);
    }
    if (document.body) {
      document.body.classList.add(FLOATING_ACTIVE_CLASS);
    }
  }

  function exitFloatingPresentation() {
    clearFloatingTagsOnly();

    try {
      const styleEl = document.getElementById(FLOATING_STYLE_ID);
      if (styleEl && styleEl.parentNode) {
        styleEl.parentNode.removeChild(styleEl);
      }
      if (document.documentElement) {
        document.documentElement.classList.remove(FLOATING_ACTIVE_CLASS);
      }
      if (document.body) {
        document.body.classList.remove(FLOATING_ACTIVE_CLASS);
      }
      if (hasSavedScroll && typeof globalThis.scrollTo === 'function') {
        globalThis.scrollTo(savedScrollX, savedScrollY);
      }
    } catch {
      // Ignore cleanup errors during teardown.
    }

    isFloatingPresentationActive = false;
    hasSavedScroll = false;
    savedScrollX = 0;
    savedScrollY = 0;
    return true;
  }

  function enterFloatingPresentation(videoEl) {
    const target = resolveFloatingContainer(videoEl);
    if (!target || !target.isConnected) {
      return false;
    }

    try {
      if (!isFloatingPresentationActive) {
        savedScrollX = Number.isFinite(globalThis.scrollX) ? globalThis.scrollX : 0;
        savedScrollY = Number.isFinite(globalThis.scrollY) ? globalThis.scrollY : 0;
        hasSavedScroll = true;
      }

      applyFloatingPresentationDOM(target);
      isFloatingPresentationActive = true;
      return true;
    } catch {
      exitFloatingPresentation();
      return false;
    }
  }

  // MARK: - Typed Command Receiver (Isolated Content World Only)

  function resolveCommandTarget() {
    if (activeMediaElement && hasUsableSource(activeMediaElement)) {
      return activeMediaElement;
    }
    const selected = selectPrimaryMediaElement(null);
    if (selected) {
      activeMediaElement = selected.el;
      return selected.el;
    }
    return null;
  }

  function executeCommand(action, value) {
    if (typeof action !== 'string') {
      return false;
    }

    if (action === 'exitFloatingPresentation') {
      return exitFloatingPresentation();
    }

    const el = resolveCommandTarget();
    if (!el) {
      return false;
    }

    hasUserInteraction = true;

    try {
      switch (action) {
        case 'play': {
          const promise = el.play();
          if (promise && typeof promise.catch === 'function') {
            promise.catch(() => {});
          }
          evaluateAndPost(el, false);
          return true;
        }

        case 'pause': {
          el.pause();
          evaluateAndPost(el, false);
          return true;
        }

        case 'togglePlayPause': {
          if (el.paused || el.ended) {
            const promise = el.play();
            if (promise && typeof promise.catch === 'function') {
              promise.catch(() => {});
            }
          } else {
            el.pause();
          }
          evaluateAndPost(el, false);
          return true;
        }

        case 'setMuted': {
          const muted = Boolean(value);
          el.muted = muted;
          if (!muted && el.volume === 0) {
            el.volume = 0.5;
          }
          evaluateAndPost(el, false);
          return true;
        }

        case 'setVolume': {
          if (typeof value !== 'number' || !Number.isFinite(value)) {
            return false;
          }
          const clamped = clampNumber(value, 0, 1);
          el.volume = clamped;
          el.muted = clamped === 0;
          evaluateAndPost(el, false);
          return true;
        }

        case 'seekTo': {
          if (typeof value !== 'number' || !Number.isFinite(value)) {
            return false;
          }
          if (isLiveMedia(el)) {
            return false;
          }
          const maxDuration =
            Number.isFinite(el.duration) && el.duration > 0 ? el.duration : Math.max(0, value);
          el.currentTime = clampNumber(value, 0, maxDuration);
          evaluateAndPost(el, false);
          return true;
        }

        case 'seekBy': {
          if (typeof value !== 'number' || !Number.isFinite(value)) {
            return false;
          }
          if (isLiveMedia(el)) {
            return false;
          }
          const base = Number.isFinite(el.currentTime) ? el.currentTime : 0;
          const maxDuration =
            Number.isFinite(el.duration) && el.duration > 0
              ? el.duration
              : Math.max(0, base + value);
          el.currentTime = clampNumber(base + value, 0, maxDuration);
          evaluateAndPost(el, false);
          return true;
        }

        case 'requestFullscreen': {
          if (typeof el.requestFullscreen === 'function') {
            const p = el.requestFullscreen();
            if (p && typeof p.catch === 'function') {
              p.catch(() => {});
            }
            return true;
          }
          if (typeof el.webkitEnterFullscreen === 'function') {
            el.webkitEnterFullscreen();
            return true;
          }
          return false;
        }

        case 'requestSystemPiP': {
          if (el.tagName !== 'VIDEO') {
            return false;
          }
          if (typeof el.webkitSetPresentationMode === 'function') {
            const nextMode =
              el.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture';
            el.webkitSetPresentationMode(nextMode);
            evaluateAndPost(el, false);
            return true;
          }
          if (typeof el.requestPictureInPicture === 'function') {
            const p = el.requestPictureInPicture();
            if (p && typeof p.catch === 'function') {
              p.catch(() => {});
            }
            evaluateAndPost(el, false);
            return true;
          }
          return false;
        }

        case 'enterFloatingPresentation': {
          return enterFloatingPresentation(el);
        }

        default:
          return false;
      }
    } catch {
      return false;
    }
  }

  Object.defineProperty(globalThis, BRIDGE_SYMBOL, {
    value: Object.freeze({ execute: executeCommand }),
    enumerable: false,
    writable: false,
    configurable: false,
  });

  // MARK: - Passive Event-Driven Listeners (Zero DOM Subtree Observer Overhead)

  const MEDIA_EVENTS = [
    'play',
    'pause',
    'ended',
    'timeupdate',
    'volumechange',
    'durationchange',
    'loadedmetadata',
    'emptied',
    'enterpictureinpicture',
    'leavepictureinpicture',
    'webkitpresentationmodechanged',
  ];

  const PASSIVE_CAPTURE = { capture: true, passive: true };
  for (let i = 0; i < MEDIA_EVENTS.length; i += 1) {
    document.addEventListener(MEDIA_EVENTS[i], handleMediaEvent, PASSIVE_CAPTURE);
  }

  const GESTURE_ONCE = { capture: true, passive: true, once: true };
  function markUserInteraction() {
    hasUserInteraction = true;
  }
  document.addEventListener('pointerdown', markUserInteraction, GESTURE_ONCE);
  document.addEventListener('keydown', markUserInteraction, GESTURE_ONCE);
  document.addEventListener('click', markUserInteraction, GESTURE_ONCE);

  function handleRouteChange() {
    documentGeneration += 1;
    lastProgressSentAt = 0;
    lastPostedSignature = null;
    if (pendingSpaTimer !== null) {
      clearTimeout(pendingSpaTimer);
    }
    pendingSpaTimer = setTimeout(() => {
      pendingSpaTimer = null;
      evaluateAndPost(null, false);
    }, 120);
  }

  function initialMediaProbe() {
    // Only inspect if the document actually contains media elements.
    if (document.querySelector('video, audio')) {
      evaluateAndPost(null, false);
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initialMediaProbe, { passive: true, once: true });
  } else {
    initialMediaProbe();
  }

  document.addEventListener('yt-navigate-finish', handleRouteChange, { passive: true });
  globalThis.addEventListener('popstate', handleRouteChange, { passive: true });
  globalThis.addEventListener('hashchange', handleRouteChange, { passive: true });
  globalThis.addEventListener(
    'pagehide',
    () => {
      exitFloatingPresentation();
      emitClearedIfNeeded();
    },
    { passive: true }
  );
})();
