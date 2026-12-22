import test from 'node:test';
import assert from 'node:assert/strict';
import {
  advancePlayback,
  clampProgress,
  formatDuration,
  getNextTrackIndex,
  getPrevTrackIndex,
  INITIAL_MUSIC_STATE,
  MUSIC_TRACKS,
} from './musicPlayer';

test('formatDuration formats seconds cleanly as m:ss', () => {
  assert.equal(formatDuration(0), '0:00');
  assert.equal(formatDuration(5), '0:05');
  assert.equal(formatDuration(65), '1:05');
  assert.equal(formatDuration(222), '3:42');
  assert.equal(formatDuration(-10), '0:00');
});

test('track index wraparound and clamping behave deterministically', () => {
  assert.equal(getNextTrackIndex(0, 4), 1);
  assert.equal(getNextTrackIndex(3, 4), 0);
  assert.equal(getPrevTrackIndex(0, 4), 3);
  assert.equal(getPrevTrackIndex(2, 4), 1);
  assert.equal(clampProgress(500, 222), 222);
  assert.equal(clampProgress(-5, 222), 0);
});

test('advancePlayback increments time while playing and auto-advances at track end', () => {
  const paused = advancePlayback({ ...INITIAL_MUSIC_STATE, isPlaying: false }, MUSIC_TRACKS, 1);
  assert.equal(paused.currentTimeSec, INITIAL_MUSIC_STATE.currentTimeSec);

  const playing = advancePlayback(
    { ...INITIAL_MUSIC_STATE, isPlaying: true, currentTimeSec: 10 },
    MUSIC_TRACKS,
    1
  );
  assert.equal(playing.currentTimeSec, 11);
  assert.equal(playing.trackIndex, 0);

  const wrapped = advancePlayback(
    {
      ...INITIAL_MUSIC_STATE,
      isPlaying: true,
      trackIndex: 0,
      currentTimeSec: MUSIC_TRACKS[0].durationSec - 1,
    },
    MUSIC_TRACKS,
    1
  );
  assert.equal(wrapped.trackIndex, 1);
  assert.equal(wrapped.currentTimeSec, 0);
});
