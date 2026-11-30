import test from 'node:test';
import assert from 'node:assert/strict';
import { createDemoState, apply, projectLog } from './store.mjs';

const WATCH_ID = 'watch-strength';
const MANUAL_ID = 'manual-sample';

function freeze(value, seen = new WeakSet()) {
  if (value && typeof value === 'object' && !seen.has(value)) {
    seen.add(value);
    Object.values(value).forEach((item) => freeze(item, seen));
    Object.freeze(value);
  }
  return value;
}

function command(state, input) {
  const originalState = structuredClone(state);
  const originalInput = structuredClone(input);
  const result = apply(freeze(state), freeze(input));
  assert.deepEqual(state, originalState, 'a command must not mutate its input state');
  assert.deepEqual(input, originalInput, 'a command must not mutate its input data');
  assert.equal(typeof result.ok, 'boolean');
  assert.ok(result.state);
  return result;
}

function projection(state) {
  const original = structuredClone(state);
  const result = projectLog(freeze(state));
  assert.deepEqual(state, original, 'projection must be pure');
  return result;
}

function success(result, id) {
  assert.equal(result.ok, true, JSON.stringify(result.error));
  if (id !== undefined) assert.equal(result.sessionId, id);
  return result.state;
}

function failure(result, originalState, code) {
  assert.equal(result.ok, false);
  assert.deepEqual(
    result.state,
    originalState,
    'failure must leave all work and receipts unchanged',
  );
  assert.equal(typeof result.error?.code, 'string');
  assert.ok(result.error.code.length > 0);
  assert.equal(typeof result.error?.message, 'string');
  if (code !== undefined) assert.equal(result.error.code, code);
}

function latest(state, id) {
  return state.sessions[id].revisions.at(-1);
}

function manualPayload(overrides = {}) {
  return {
    activity: 'strength',
    startedAt: '2035-02-15T09:00:00-07:00',
    durationMinutes: null,
    exercises: [{ name: 'Dumbbell row', loadKg: null, reps: null }],
    feeling: null,
    ...overrides,
  };
}

function manualSave(id, payload = manualPayload(), commandId = `save-${id}`) {
  return { kind: 'save-manual', commandId, sessionId: id, payload };
}

function assertWatchSummary(session, observation) {
  assert.deepEqual(session.observation, observation, 'retain the complete imported observation');
  const revision = session.revisions.at(-1);
  assert.equal(revision.activity, observation.activity);
  assert.equal(Date.parse(revision.startedAt), Date.parse(observation.startedAt));
  assert.equal(revision.durationMinutes, observation.durationMinutes);
}

test('the fresh demo has a separate Watch inbox entry and saved manual entry', () => {
  const state = createDemoState();
  const view = projection(state);
  assert.equal(state.version, 1);
  assert.equal(view.inbox.length, 1);
  assert.equal(view.history.length, 1);
  assert.equal(view.inbox[0].id, WATCH_ID);
  assert.equal(view.history[0].id, MANUAL_ID);
  assert.equal(view.inbox[0].phase, 'review');
  assert.equal(view.inbox[0].origin, 'apple-watch');
  assert.equal(view.history[0].phase, 'saved');
  assert.equal(view.history[0].origin, 'manual');
  assert.equal(view.history[0].observation, null);
  assert.equal(view.inbox[0].revision, latest(state, WATCH_ID).version);
  assert.equal(view.history[0].revision, latest(state, MANUAL_ID).version);
  assert.equal(view.inbox[0].correctionCount, 0);
  assert.equal(view.history[0].correctionCount, 0);
});

test('manual save preserves blank optional values and does not complete any Watch review', () => {
  const before = createDemoState();
  const payload = manualPayload();
  const after = success(command(before, manualSave('manual-new', payload)), 'manual-new');
  const session = after.sessions['manual-new'];
  assert.equal(session.id, 'manual-new');
  assert.equal(session.phase, 'saved');
  assert.equal(session.origin, 'manual');
  assert.equal(session.observation, null);
  assert.equal(session.revisions.length, 1);
  assert.equal(latest(after, session.id).action, 'create');
  assert.equal(latest(after, session.id).durationMinutes, null);
  assert.equal(latest(after, session.id).feeling, null);
  assert.deepEqual(latest(after, session.id).exercises, payload.exercises);
  assert.equal(Date.parse(latest(after, session.id).startedAt), Date.parse(payload.startedAt));
  assert.deepEqual(after.sessions[WATCH_ID], before.sessions[WATCH_ID]);
  const view = projection(after);
  assert.equal(view.inbox.length, 1);
  const entry = view.history.find((item) => item.id === session.id);
  assert.equal(entry.durationMinutes, null);
  assert.equal(entry.feeling, null);
  assert.equal(entry.exercises[0].loadKg, null);
  assert.equal(entry.exercises[0].reps, null);
});

test('manual save also permits a session with no exercises', () => {
  const state = success(
    command(
      createDemoState(),
      manualSave(
        'walk-new',
        manualPayload({
          activity: 'walk',
          durationMinutes: 25,
          exercises: [],
          feeling: 'easy',
        }),
      ),
    ),
  );
  const entry = projection(state).history.find((item) => item.id === 'walk-new');
  assert.equal(entry.activity, 'walk');
  assert.equal(entry.durationMinutes, 25);
  assert.deepEqual(entry.exercises, []);
  assert.equal(entry.feeling, 'easy');
});

test('an exact manual command retry has one effect and a changed retry conflicts', () => {
  const input = manualSave('manual-retry');
  const once = success(command(createDemoState(), input), 'manual-retry');
  const replay = command(once, structuredClone(input));
  success(replay, 'manual-retry');
  assert.equal(replay.replay, true);
  assert.deepEqual(replay.state, once);
  const different = structuredClone(input);
  different.payload.feeling = 'hard';
  failure(command(once, different), once, 'command-conflict');
});

test('reviewing the Watch workout moves that identity to history and keeps the observation', () => {
  const before = createDemoState();
  const observation = structuredClone(before.sessions[WATCH_ID].observation);
  const oldRevision = structuredClone(latest(before, WATCH_ID));
  const input = {
    kind: 'review',
    commandId: 'review-watch',
    sessionId: WATCH_ID,
    expectedRevision: oldRevision.version,
    payload: { exercises: [{ name: 'Goblet squat', loadKg: null, reps: null }], feeling: 'steady' },
  };
  const after = success(command(before, input), WATCH_ID);
  const session = after.sessions[WATCH_ID];
  assert.equal(session.phase, 'saved');
  assert.equal(session.revisions.length, before.sessions[WATCH_ID].revisions.length + 1);
  assert.deepEqual(session.revisions[0], before.sessions[WATCH_ID].revisions[0]);
  assert.equal(latest(after, WATCH_ID).action, 'review');
  assert.equal(latest(after, WATCH_ID).version, oldRevision.version + 1);
  assert.deepEqual(latest(after, WATCH_ID).exercises, input.payload.exercises);
  assert.equal(latest(after, WATCH_ID).feeling, 'steady');
  assertWatchSummary(session, observation);
  const view = projection(after);
  assert.equal(view.inbox.length, 0);
  assert.equal(view.history.filter((item) => item.id === WATCH_ID).length, 1);
  assert.equal(view.history.find((item) => item.id === WATCH_ID).correctionCount, 0);
  const replay = command(after, structuredClone(input));
  success(replay, WATCH_ID);
  assert.equal(
    replay.replay,
    true,
    'the original review retry must precede phase/revision rejection',
  );
  assert.deepEqual(replay.state, after);
});

test('the same Watch observation is reconciled by source identity before and after review', () => {
  const initial = createDemoState();
  const observation = structuredClone(initial.sessions[WATCH_ID].observation);
  const repeated = success(
    command(initial, {
      kind: 'receive',
      commandId: 'receive-again',
      sessionId: 'incoming-alias',
      observation,
    }),
    WATCH_ID,
  );
  assert.deepEqual(projection(repeated), projection(initial));
  assert.equal(repeated.sessions['incoming-alias'], undefined);
  const reviewed = success(
    command(repeated, {
      kind: 'review',
      commandId: 'review-before-repeat',
      sessionId: WATCH_ID,
      expectedRevision: latest(repeated, WATCH_ID).version,
      payload: { exercises: [], feeling: null },
    }),
    WATCH_ID,
  );
  const again = success(
    command(reviewed, {
      kind: 'receive',
      commandId: 'receive-after-review',
      sessionId: 'another-alias',
      observation,
    }),
    WATCH_ID,
  );
  assert.deepEqual(projection(again), projection(reviewed));
  assert.deepEqual(again.sessions[WATCH_ID], reviewed.sessions[WATCH_ID]);
  assert.equal(again.sessions['another-alias'], undefined);
});

test('a conflicting observation with the same source identity fails without partial work', () => {
  const state = createDemoState();
  const observation = structuredClone(state.sessions[WATCH_ID].observation);
  observation.durationMinutes += 1;
  failure(
    command(state, {
      kind: 'receive',
      commandId: 'receive-conflict',
      sessionId: 'conflicting-copy',
      observation,
    }),
    state,
    'source-conflict',
  );
});

test('overlap and matching summaries do not merge manual work with a Watch record', () => {
  const initial = createDemoState();
  const observation = structuredClone(initial.sessions[WATCH_ID].observation);
  const payload = manualPayload({
    activity: observation.activity,
    startedAt: observation.startedAt,
    durationMinutes: observation.durationMinutes,
    exercises: [],
  });
  const manual = success(command(initial, manualSave('manual-overlap', payload)), 'manual-overlap');
  assert.deepEqual(manual.sessions[WATCH_ID], initial.sessions[WATCH_ID]);
  assert.equal(manual.sessions['manual-overlap'].origin, 'manual');
  assert.equal(manual.sessions['manual-overlap'].observation, null);
  const distinct = success(
    command(manual, {
      kind: 'receive',
      commandId: 'receive-distinct-source-id',
      sessionId: 'watch-overlap',
      observation: { ...observation, externalId: `${observation.externalId}-distinct` },
    }),
    'watch-overlap',
  );
  assert.equal(Object.keys(distinct.sessions).length, Object.keys(initial.sessions).length + 2);
  const view = projection(distinct);
  assert.equal(view.inbox.length, 2);
  assert.ok(view.history.some((item) => item.id === 'manual-overlap'));
});

test('a manual correction preserves identity and old revisions and advances the view', () => {
  const before = createDemoState();
  const oldSession = structuredClone(before.sessions[MANUAL_ID]);
  const payload = manualPayload({
    activity: 'hybrid',
    startedAt: '2035-02-18T18:00:00-07:00',
    durationMinutes: 60,
    exercises: [{ name: 'Row', loadKg: 0, reps: 10 }],
    feeling: 'hard',
  });
  const after = success(
    command(before, {
      kind: 'correct',
      commandId: 'correct-manual',
      sessionId: MANUAL_ID,
      expectedRevision: oldSession.revisions.at(-1).version,
      payload,
    }),
    MANUAL_ID,
  );
  const session = after.sessions[MANUAL_ID];
  assert.equal(session.id, MANUAL_ID);
  assert.equal(session.phase, 'saved');
  assert.equal(session.origin, 'manual');
  assert.equal(session.observation, null);
  assert.deepEqual(session.revisions.slice(0, -1), oldSession.revisions);
  assert.equal(session.revisions.length, oldSession.revisions.length + 1);
  const revision = latest(after, MANUAL_ID);
  assert.equal(revision.action, 'correct');
  assert.equal(revision.version, oldSession.revisions.at(-1).version + 1);
  assert.equal(revision.activity, payload.activity);
  assert.equal(Date.parse(revision.startedAt), Date.parse(payload.startedAt));
  assert.equal(revision.durationMinutes, payload.durationMinutes);
  assert.deepEqual(
    revision.exercises,
    payload.exercises,
    'an explicit zero load is different from unknown',
  );
  const entry = projection(after).history.find((item) => item.id === MANUAL_ID);
  assert.equal(entry.revision, revision.version);
  assert.equal(entry.correctionCount, 1);
  assert.equal(entry.activity, 'hybrid');
  assert.equal(entry.feeling, 'hard');
});

test('a correction retry is recognized before stale checks and changed data conflicts', () => {
  const before = createDemoState();
  const input = {
    kind: 'correct',
    commandId: 'correct-retry',
    sessionId: MANUAL_ID,
    expectedRevision: latest(before, MANUAL_ID).version,
    payload: manualPayload({ feeling: 'steady' }),
  };
  const once = success(command(before, input), MANUAL_ID);
  const replay = command(once, structuredClone(input));
  success(replay, MANUAL_ID);
  assert.equal(replay.replay, true);
  assert.deepEqual(replay.state, once);
  const different = structuredClone(input);
  different.payload.feeling = 'hard';
  failure(command(once, different), once, 'command-conflict');
  failure(
    command(once, { ...structuredClone(input), commandId: 'outdated-editor' }),
    once,
    'stale-revision',
  );
});

test('a stale Watch review cannot save an inbox entry or alter its source data', () => {
  const state = createDemoState();
  failure(
    command(state, {
      kind: 'review',
      commandId: 'stale-review',
      sessionId: WATCH_ID,
      expectedRevision: latest(state, WATCH_ID).version - 1,
      payload: { exercises: [], feeling: 'easy' },
    }),
    state,
    'stale-revision',
  );
});

test('Watch corrections change only user annotations and append to the same identity', () => {
  const initial = createDemoState();
  const observation = structuredClone(initial.sessions[WATCH_ID].observation);
  const reviewed = success(
    command(initial, {
      kind: 'review',
      commandId: 'review-for-correction',
      sessionId: WATCH_ID,
      expectedRevision: latest(initial, WATCH_ID).version,
      payload: { exercises: [{ name: 'Row', loadKg: null, reps: null }], feeling: 'steady' },
    }),
  );
  const oldRevisions = structuredClone(reviewed.sessions[WATCH_ID].revisions);
  const annotations = { exercises: [{ name: 'Row', loadKg: 12.5, reps: 8 }], feeling: 'hard' };
  const corrected = success(
    command(reviewed, {
      kind: 'correct',
      commandId: 'correct-watch',
      sessionId: WATCH_ID,
      expectedRevision: latest(reviewed, WATCH_ID).version,
      payload: annotations,
    }),
    WATCH_ID,
  );
  assert.deepEqual(corrected.sessions[WATCH_ID].revisions.slice(0, -1), oldRevisions);
  assert.equal(latest(corrected, WATCH_ID).version, oldRevisions.at(-1).version + 1);
  assert.equal(latest(corrected, WATCH_ID).action, 'correct');
  assert.deepEqual(latest(corrected, WATCH_ID).exercises, annotations.exercises);
  assert.equal(latest(corrected, WATCH_ID).feeling, annotations.feeling);
  assertWatchSummary(corrected.sessions[WATCH_ID], observation);
  const entry = projection(corrected).history.find((item) => item.id === WATCH_ID);
  assert.equal(entry.correctionCount, 1);
  assert.equal(entry.revision, latest(corrected, WATCH_ID).version);
});

test('correction requires a saved entry and never edits an unreviewed Watch sample', () => {
  const state = createDemoState();
  failure(
    command(state, {
      kind: 'correct',
      commandId: 'correct-before-review',
      sessionId: WATCH_ID,
      expectedRevision: latest(state, WATCH_ID).version,
      payload: { exercises: [], feeling: null },
    }),
    state,
  );
});

test('attempted Watch summary changes cannot rewrite imported evidence', () => {
  const initial = createDemoState();
  const observation = structuredClone(initial.sessions[WATCH_ID].observation);
  const reviewed = success(
    command(initial, {
      kind: 'review',
      commandId: 'review-before-summary-attempt',
      sessionId: WATCH_ID,
      expectedRevision: latest(initial, WATCH_ID).version,
      payload: { exercises: [], feeling: null },
    }),
  );
  const result = command(reviewed, {
    kind: 'correct',
    commandId: 'attempt-summary-change',
    sessionId: WATCH_ID,
    expectedRevision: latest(reviewed, WATCH_ID).version,
    payload: {
      activity: 'walk',
      startedAt: '2035-02-28T01:00:00-07:00',
      durationMinutes: 1,
      exercises: [],
      feeling: 'easy',
    },
  });
  if (result.ok) {
    assertWatchSummary(result.state.sessions[WATCH_ID], observation);
    assert.equal(result.state.sessions[WATCH_ID].origin, 'apple-watch');
  } else {
    failure(result, reviewed);
  }
});

test('history sorting uses descending instants then a deterministic ID tie break', () => {
  let state = createDemoState();
  for (const id of ['zeta', 'alpha']) {
    state = success(
      command(state, manualSave(id, manualPayload({ startedAt: '2035-02-27T09:00:00-07:00' }))),
    );
  }
  state = success(
    command(
      state,
      manualSave('later-instant', manualPayload({ startedAt: '2035-02-27T16:15:00+00:00' })),
    ),
  );
  const entries = projection(state).history;
  assert.deepEqual(
    entries
      .filter((entry) => ['zeta', 'alpha', 'later-instant'].includes(entry.id))
      .map((entry) => entry.id),
    ['later-instant', 'alpha', 'zeta'],
  );
  for (let index = 1; index < entries.length; index += 1) {
    const previous = entries[index - 1];
    const current = entries[index];
    assert.ok(Date.parse(previous.startedAt) >= Date.parse(current.startedAt));
    if (Date.parse(previous.startedAt) === Date.parse(current.startedAt))
      assert.ok(previous.id < current.id);
  }
});

test('invalid manual fields are rejected atomically without storing failed command receipts', async (t) => {
  const variants = [
    ['missing timestamp offset', { startedAt: '2035-02-15T09:00:00' }],
    ['invalid timestamp', { startedAt: 'not-a-date' }],
    ['zero duration', { durationMinutes: 0 }],
    ['fractional duration', { durationMinutes: 1.5 }],
    ['negative duration', { durationMinutes: -1 }],
    ['unsupported activity', { activity: 'cycling' }],
    ['unsupported feeling', { feeling: 'unknown-feeling' }],
    ['blank exercise name', { exercises: [{ name: '   ', loadKg: null, reps: null }] }],
    ['negative load', { exercises: [{ name: 'Row', loadKg: -1, reps: null }] }],
    ['infinite load', { exercises: [{ name: 'Row', loadKg: Infinity, reps: null }] }],
    ['NaN load', { exercises: [{ name: 'Row', loadKg: NaN, reps: null }] }],
    ['string load', { exercises: [{ name: 'Row', loadKg: '10', reps: null }] }],
    ['zero repetitions', { exercises: [{ name: 'Row', loadKg: null, reps: 0 }] }],
    ['fractional repetitions', { exercises: [{ name: 'Row', loadKg: null, reps: 2.5 }] }],
    ['negative repetitions', { exercises: [{ name: 'Row', loadKg: null, reps: -1 }] }],
    ['string repetitions', { exercises: [{ name: 'Row', loadKg: null, reps: '8' }] }],
  ];
  for (const [title, changes] of variants) {
    await t.test(title, () => {
      const state = createDemoState();
      failure(
        command(state, manualSave('invalid-session', manualPayload(changes), `invalid-${title}`)),
        state,
      );
    });
  }
});

test('an existing session ID cannot be overwritten by another manual create command', () => {
  const state = createDemoState();
  failure(
    command(state, manualSave(MANUAL_ID, manualPayload(), 'overwrite-existing-manual')),
    state,
  );
});
