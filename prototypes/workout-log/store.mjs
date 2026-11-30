/** Pure, in-memory domain for the synthetic workout-log prototype. */

const ACTIVITIES = new Set(['strength', 'hybrid', 'walk', 'run', 'stair-stepper', 'other']);
const FEELINGS = new Set([null, 'easy', 'steady', 'hard']);
const PAYLOAD_KEYS = ['activity', 'startedAt', 'durationMinutes', 'exercises', 'feeling'];
const OBSERVATION_KEYS = ['source', 'externalId', 'activity', 'startedAt', 'durationMinutes'];
const has = (object, key) => Object.prototype.hasOwnProperty.call(object, key);

class Invalid extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function fail(code, message) {
  throw new Invalid(code, message);
}

function isObject(value) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return false;
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function keysExactly(value, keys, label) {
  if (
    !isObject(value) ||
    Object.keys(value).length !== keys.length ||
    keys.some((key) => !has(value, key))
  ) {
    fail('invalid-input', `${label} has missing or unsupported fields.`);
  }
}

function identity(value, label) {
  if (typeof value !== 'string' || !value.trim())
    fail('invalid-input', `${label} must be a nonempty string.`);
  return value;
}

/** JSON object key order has no meaning; array order and explicit values do. */
function canonical(value, parents = new Set()) {
  if (value === null || typeof value === 'string' || typeof value === 'boolean')
    return JSON.stringify(value);
  if (typeof value === 'number' && Number.isFinite(value)) return JSON.stringify(value);
  if ((!Array.isArray(value) && !isObject(value)) || parents.has(value)) {
    fail('invalid-input', 'Commands and state must contain plain JSON values.');
  }
  const next = new Set(parents);
  next.add(value);
  if (Array.isArray(value)) {
    const parts = [];
    for (let index = 0; index < value.length; index += 1) {
      if (!has(value, index)) fail('invalid-input', 'Sparse arrays are not plain JSON.');
      parts.push(canonical(value[index], next));
    }
    return `[${parts.join(',')}]`;
  }
  const descriptors = Object.getOwnPropertyDescriptors(value);
  if (
    Reflect.ownKeys(descriptors).some(
      (key) => typeof key !== 'string' || !has(descriptors[key], 'value'),
    )
  ) {
    fail('invalid-input', 'Accessors and symbols are not plain JSON.');
  }
  return `{${Object.keys(value)
    .sort()
    .map((key) => `${JSON.stringify(key)}:${canonical(value[key], next)}`)
    .join(',')}}`;
}

function copy(value) {
  if (value === null || typeof value !== 'object') return value;
  if (Array.isArray(value)) return value.map(copy);
  const result = {};
  for (const key of Object.keys(value)) {
    Object.defineProperty(result, key, {
      value: copy(value[key]),
      writable: true,
      enumerable: true,
      configurable: true,
    });
  }
  return result;
}

/** Validate calendar components before Date.parse can normalize an invalid date. */
function timestamp(value) {
  if (typeof value !== 'string')
    fail('invalid-input', 'Start time must include an explicit UTC offset.');
  const match =
    /^([+-]\d{6}|\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|[+-]\d{2}:\d{2})$/.exec(
      value,
    );
  if (!match)
    fail('invalid-input', 'Start time must be an ISO timestamp with an explicit UTC offset.');
  const [, yearText, monthText, dayText, hourText, minuteText, secondsText, fractionText, offset] =
    match;
  const year = Number(yearText),
    month = Number(monthText),
    day = Number(dayText);
  const hour = Number(hourText),
    minute = Number(minuteText),
    second = Number(secondsText || 0);
  const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
  const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  const offsetHour = offset === 'Z' ? 0 : Number(offset.slice(1, 3));
  const offsetMinute = offset === 'Z' ? 0 : Number(offset.slice(4, 6));
  if (
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > days[month - 1] ||
    hour > 23 ||
    minute > 59 ||
    second > 59 ||
    offsetHour > 23 ||
    offsetMinute > 59
  ) {
    fail('invalid-input', 'Start time contains an invalid calendar date or clock time.');
  }
  const whole = `${yearText}-${monthText}-${dayText}T${hourText}:${minuteText}:${secondsText || '00'}${offset}`;
  const milliseconds = Date.parse(whole);
  if (!Number.isFinite(milliseconds))
    fail('invalid-input', 'Start time is outside the supported ISO date range.');
  // Keep submillisecond precision rather than declaring distinct instants equal.
  const fraction = (fractionText || '').replace(/0+$/, '').padEnd(3, '0');
  const utcSecond = new Date(milliseconds).toISOString().slice(0, -5);
  return { value: `${utcSecond}.${fraction}Z`, milliseconds, fraction };
}

function duration(value) {
  if (value !== null && (!Number.isSafeInteger(value) || value <= 0)) {
    fail('invalid-input', 'Duration must be unknown or a positive whole number of minutes.');
  }
  return value;
}

function activity(value) {
  if (!ACTIVITIES.has(value)) fail('invalid-input', 'Choose a supported activity.');
  return value;
}

function exercises(value) {
  if (!Array.isArray(value)) fail('invalid-input', 'Exercises must be a list.');
  return value.map((entry) => {
    keysExactly(entry, ['name', 'loadKg', 'reps'], 'Exercise');
    if (typeof entry.name !== 'string' || !entry.name.trim())
      fail('invalid-input', 'Exercise names cannot be blank.');
    if (
      entry.loadKg !== null &&
      (typeof entry.loadKg !== 'number' || !Number.isFinite(entry.loadKg) || entry.loadKg < 0)
    ) {
      fail('invalid-input', 'Load must be unknown or a finite nonnegative number in kilograms.');
    }
    if (entry.reps !== null && (!Number.isSafeInteger(entry.reps) || entry.reps <= 0)) {
      fail('invalid-input', 'Repetitions must be unknown or a positive whole number.');
    }
    return { name: entry.name.trim(), loadKg: entry.loadKg, reps: entry.reps };
  });
}

function details(payload) {
  keysExactly(payload, ['exercises', 'feeling'], 'Watch review or correction');
  if (!FEELINGS.has(payload.feeling))
    fail('invalid-input', 'Choose an allowed feeling or leave it unknown.');
  return { exercises: exercises(payload.exercises), feeling: payload.feeling };
}

function manualPayload(payload) {
  keysExactly(payload, PAYLOAD_KEYS, 'Manual session');
  const detail = details({ exercises: payload.exercises, feeling: payload.feeling });
  return {
    activity: activity(payload.activity),
    startedAt: timestamp(payload.startedAt).value,
    durationMinutes: duration(payload.durationMinutes),
    ...detail,
  };
}

function observationFacts(value) {
  keysExactly(value, OBSERVATION_KEYS, 'Watch observation');
  if (value.source !== 'apple-watch')
    fail('invalid-input', 'Watch observations require the apple-watch source.');
  return {
    source: value.source,
    externalId: identity(value.externalId, 'External ID'),
    activity: activity(value.activity),
    startedAt: timestamp(value.startedAt).value,
    durationMinutes: duration(value.durationMinutes),
  };
}

function watchPayload(observation, detail) {
  const facts = observationFacts(observation);
  return {
    activity: facts.activity,
    startedAt: facts.startedAt,
    durationMinutes: facts.durationMinutes,
    ...detail,
  };
}

function current(session) {
  return session.revisions[session.revisions.length - 1];
}

function checkState(state) {
  if (
    !isObject(state) ||
    state.version !== 1 ||
    !isObject(state.sessions) ||
    !isObject(state.receipts)
  ) {
    fail('invalid-state', 'This is not a supported workout-log state.');
  }
  canonical(state);
  const sources = new Set();
  for (const [id, session] of Object.entries(state.sessions)) {
    if (
      !isObject(session) ||
      session.id !== id ||
      !['review', 'saved'].includes(session.phase) ||
      !['manual', 'apple-watch'].includes(session.origin) ||
      !Array.isArray(session.revisions) ||
      session.revisions.length === 0
    ) {
      fail('invalid-state', 'A session has an invalid identity, phase or revision history.');
    }
    identity(id, 'Session ID');
    const isWatch = session.origin === 'apple-watch';
    let facts = null;
    if (isWatch) {
      facts = observationFacts(session.observation);
      const key = canonical([facts.source, facts.externalId]);
      if (sources.has(key)) fail('invalid-state', 'A Watch source identity has multiple sessions.');
      sources.add(key);
    } else if (session.observation !== null || session.phase !== 'saved') {
      fail('invalid-state', 'A manual session must be saved and have no Watch observation.');
    }
    session.revisions.forEach((revision, index) => {
      if (
        !isObject(revision) ||
        revision.version !== index + 1 ||
        !['create', 'receive', 'review', 'correct'].includes(revision.action)
      ) {
        fail('invalid-state', 'Session revisions must have consecutive versions.');
      }
      const data = manualPayload(
        Object.fromEntries(PAYLOAD_KEYS.map((key) => [key, revision[key]])),
      );
      if (
        isWatch &&
        (data.activity !== facts.activity ||
          data.startedAt !== facts.startedAt ||
          data.durationMinutes !== facts.durationMinutes)
      ) {
        fail('invalid-state', 'A Watch revision cannot replace the received summary.');
      }
      const action =
        index === 0
          ? isWatch
            ? 'receive'
            : 'create'
          : isWatch && index === 1
            ? 'review'
            : 'correct';
      if (revision.action !== action)
        fail('invalid-state', 'The revision action does not match the session lifecycle.');
    });
    if (isWatch && (session.phase === 'review') !== (session.revisions.length === 1)) {
      fail('invalid-state', 'The Watch review phase does not match its revision history.');
    }
  }
  for (const receipt of Object.values(state.receipts)) {
    if (
      !isObject(receipt) ||
      typeof receipt.fingerprint !== 'string' ||
      !has(state.sessions, receipt.sessionId)
    ) {
      fail('invalid-state', 'A command receipt has no corresponding session.');
    }
  }
}

function success(state, commandId, fingerprint, sessionId, replay, changedSession = null) {
  const next = copy(state);
  if (changedSession !== null) {
    Object.defineProperty(next.sessions, sessionId, {
      value: copy(changedSession),
      writable: true,
      enumerable: true,
      configurable: true,
    });
  }
  Object.defineProperty(next.receipts, commandId, {
    value: { fingerprint, sessionId },
    writable: true,
    enumerable: true,
    configurable: true,
  });
  return { ok: true, state: next, sessionId, replay };
}

export function apply(state, command) {
  try {
    checkState(state);
    if (!isObject(command)) fail('invalid-input', 'Provide a command.');
    const commandId = identity(command.commandId, 'Command ID');
    const fingerprint = canonical(command);
    if (has(state.receipts, commandId)) {
      const receipt = state.receipts[commandId];
      if (receipt.fingerprint !== fingerprint)
        fail('command-conflict', 'This command ID was already used for different data.');
      return { ok: true, state, sessionId: receipt.sessionId, replay: true };
    }
    const sessionId = identity(command.sessionId, 'Session ID');
    if (command.kind === 'save-manual') {
      keysExactly(command, ['kind', 'commandId', 'sessionId', 'payload'], 'Manual-save command');
      const payload = manualPayload(command.payload);
      if (has(state.sessions, sessionId))
        fail('session-conflict', 'This session ID already exists.');
      return success(state, commandId, fingerprint, sessionId, false, {
        id: sessionId,
        phase: 'saved',
        origin: 'manual',
        observation: null,
        revisions: [{ version: 1, action: 'create', ...payload }],
      });
    }
    if (command.kind === 'receive') {
      keysExactly(command, ['kind', 'commandId', 'sessionId', 'observation'], 'Receipt command');
      const facts = observationFacts(command.observation);
      const match = Object.values(state.sessions).find(
        (session) =>
          session.origin === 'apple-watch' &&
          session.observation.source === facts.source &&
          session.observation.externalId === facts.externalId,
      );
      if (match) {
        if (canonical(observationFacts(match.observation)) !== canonical(facts)) {
          fail(
            'source-conflict',
            'The received summary differs from the saved observation with this source identity.',
          );
        }
        return success(state, commandId, fingerprint, match.id, true);
      }
      if (has(state.sessions, sessionId))
        fail('session-conflict', 'This session ID already belongs to another record.');
      return success(state, commandId, fingerprint, sessionId, false, {
        id: sessionId,
        phase: 'review',
        origin: 'apple-watch',
        observation: copy(command.observation),
        revisions: [
          {
            version: 1,
            action: 'receive',
            ...watchPayload(command.observation, { exercises: [], feeling: null }),
          },
        ],
      });
    }
    if (command.kind === 'review' || command.kind === 'correct') {
      keysExactly(
        command,
        ['kind', 'commandId', 'sessionId', 'expectedRevision', 'payload'],
        'Revision command',
      );
      if (!has(state.sessions, sessionId)) fail('not-found', 'The session was not found.');
      const session = state.sessions[sessionId];
      const latest = current(session);
      if (!Number.isSafeInteger(command.expectedRevision) || command.expectedRevision < 0) {
        fail('invalid-input', 'Expected revision must be a nonnegative whole version number.');
      }
      if (command.expectedRevision !== latest.version)
        fail('stale-revision', 'The session changed. Review the current version before saving.');
      if (
        command.kind === 'review' &&
        (session.origin !== 'apple-watch' || session.phase !== 'review')
      ) {
        fail('invalid-phase', 'Only a Watch workout awaiting review can be reviewed.');
      }
      if (command.kind === 'correct' && session.phase !== 'saved')
        fail('invalid-phase', 'Save the session before correcting it.');
      if (latest.version === Number.MAX_SAFE_INTEGER)
        fail('invalid-state', 'The revision history cannot be extended safely.');
      const payload =
        session.origin === 'apple-watch'
          ? watchPayload(session.observation, details(command.payload))
          : manualPayload(command.payload);
      return success(state, commandId, fingerprint, sessionId, false, {
        ...copy(session),
        phase: 'saved',
        revisions: [
          ...copy(session.revisions),
          { version: latest.version + 1, action: command.kind, ...payload },
        ],
      });
    }
    fail('invalid-command', 'Unknown workout-log command.');
  } catch (error) {
    if (!(error instanceof Invalid)) throw error;
    return { ok: false, state, error: { code: error.code, message: error.message } };
  }
}

function compareEntries(left, right) {
  const a = timestamp(left.startedAt),
    b = timestamp(right.startedAt);
  if (a.milliseconds !== b.milliseconds) return b.milliseconds - a.milliseconds;
  const width = Math.max(a.fraction.length, b.fraction.length);
  const af = a.fraction.padEnd(width, '0'),
    bf = b.fraction.padEnd(width, '0');
  if (af !== bf) return af < bf ? 1 : -1;
  return left.id < right.id ? -1 : left.id > right.id ? 1 : 0;
}

export function projectLog(state) {
  checkState(state);
  const inbox = [],
    history = [];
  for (const session of Object.values(state.sessions)) {
    const latest = current(session);
    const entry = {
      id: session.id,
      phase: session.phase,
      origin: session.origin,
      observation: copy(session.observation),
      revision: latest.version,
      correctionCount: session.revisions.filter((revision) => revision.action === 'correct').length,
      activity: latest.activity,
      startedAt: latest.startedAt,
      durationMinutes: latest.durationMinutes,
      exercises: copy(latest.exercises),
      feeling: latest.feeling,
    };
    (session.phase === 'review' ? inbox : history).push(entry);
  }
  inbox.sort(compareEntries);
  history.sort(compareEntries);
  return { inbox, history };
}

export function createDemoState() {
  const observation = {
    source: 'apple-watch',
    externalId: 'synthetic-watch-strength-2035-02-05',
    activity: 'strength',
    startedAt: '2035-02-05T17:20:00-07:00',
    durationMinutes: 65,
  };
  return {
    version: 1,
    sessions: {
      'watch-strength': {
        id: 'watch-strength',
        phase: 'review',
        origin: 'apple-watch',
        observation: copy(observation),
        revisions: [
          {
            version: 1,
            action: 'receive',
            ...watchPayload(observation, { exercises: [], feeling: null }),
          },
        ],
      },
      'manual-sample': {
        id: 'manual-sample',
        phase: 'saved',
        origin: 'manual',
        observation: null,
        revisions: [
          {
            version: 1,
            action: 'create',
            ...manualPayload({
              activity: 'strength',
              startedAt: '2035-02-03T17:20:00-07:00',
              durationMinutes: 60,
              exercises: [
                { name: 'Goblet squat', loadKg: null, reps: null },
                { name: 'Seated row', loadKg: null, reps: null },
              ],
              feeling: 'steady',
            }),
          },
        ],
      },
    },
    receipts: {},
  };
}
