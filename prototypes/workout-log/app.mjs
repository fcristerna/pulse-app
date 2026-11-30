import { apply, createDemoState, projectLog } from './store.mjs';

const activities = {
  strength: 'Strength training',
  hybrid: 'Hybrid training',
  walk: 'Walking',
  run: 'Running',
  'stair-stepper': 'Stair stepper',
  other: 'Other activity',
};
const feelings = { easy: 'Easy', steady: 'Steady', hard: 'Hard', '': 'Not logged' };
const demoDate = '2035-02-05T18:30:00-07:00';
const demoOffsetHours = -7;
const main = document.querySelector('#main');
let workoutLog = createDemoState();
let page = { view: 'today' };
let notice = '';
let commandSequence = 0;
let exerciseSequence = 0;

function text(value) {
  return String(value ?? '').replace(
    /[&<>"']/g,
    (character) =>
      ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[character],
  );
}

function localDate(iso) {
  return new Date(Date.parse(iso) + demoOffsetHours * 3_600_000);
}

function dayLabel(iso, long = false) {
  return new Intl.DateTimeFormat('en-GB', {
    ...(long ? { weekday: 'long', year: 'numeric' } : {}),
    day: 'numeric',
    month: long ? 'long' : 'short',
    timeZone: 'UTC',
  }).format(localDate(iso));
}

function timeLabel(iso) {
  return new Intl.DateTimeFormat('en-US', {
    hour: 'numeric',
    minute: '2-digit',
    timeZone: 'UTC',
  }).format(localDate(iso));
}

function localInput(iso) {
  return localDate(iso).toISOString().slice(0, 16);
}

function durationLabel(minutes) {
  return minutes == null ? 'Not logged' : minutes + ' min';
}

function item(id) {
  const projection = projectLog(workoutLog);
  return [...projection.inbox, ...projection.history].find((record) => record.id === id);
}

function recordSource(record) {
  return record.origin === 'apple-watch' ? 'Apple Watch' : 'Manual';
}

function metadata(record) {
  return `<dl class="metadata">
    <div><dt>Activity</dt><dd>${activities[record.activity]}</dd></div>
    <div><dt>Started</dt><dd>${dayLabel(record.startedAt)} at ${timeLabel(record.startedAt)}</dd></div>
    <div><dt>Duration</dt><dd>${durationLabel(record.durationMinutes)}</dd></div>
    <div><dt>Source</dt><dd>${recordSource(record)}</dd></div>
  </dl>`;
}

function logList(records) {
  if (!records.length) return '<p class="empty">No sessions saved yet.</p>';
  return (
    '<ul class="log-list">' +
    records
      .map((record) => {
        const summary = record.exercises.length
          ? record.exercises
              .slice(0, 2)
              .map((exercise) => exercise.name)
              .join(', ')
          : record.feeling
            ? 'Felt ' + feelings[record.feeling].toLowerCase()
            : 'No exercises logged';
        return `<li class="log-row">
      <time class="when" datetime="${text(record.startedAt)}">${dayLabel(record.startedAt)}</time>
      <div>
        <h3>${activities[record.activity]}</h3>
        <p class="sub">${recordSource(record)} / ${text(summary)}</p>
      </div>
      <button class="text-btn" data-action="detail" data-id="${text(record.id)}" aria-label="View ${activities[record.activity].toLowerCase()} on ${dayLabel(record.startedAt)}">View</button>
    </li>`;
      })
      .join('') +
    '</ul>'
  );
}

function today() {
  const { inbox, history } = projectLog(workoutLog);
  const watch = inbox[0];
  return `<div class="page-head">
    <p class="date"><time datetime="2035-02-05">${dayLabel(demoDate, true)}</time></p>
    <h1 tabindex="-1">Today</h1>
  </div>
  <div class="today-grid">
    <section class="receipt" aria-label="Watch workouts">
      ${
        watch
          ? `<p class="source">From Apple Watch</p>
        <h2>A workout to review</h2>
        <div class="receipt-foot">
          <dl class="receipt-facts">
            <div class="fact"><dt>Activity</dt><dd>${activities[watch.activity]}</dd></div>
            <div class="fact"><dt>Started</dt><dd>${timeLabel(watch.startedAt)}</dd></div>
            <div class="fact"><dt>Duration</dt><dd>${durationLabel(watch.durationMinutes)}</dd></div>
          </dl>
          <button class="btn btn-light" data-action="review" data-id="${text(watch.id)}">Review workout</button>
        </div>`
          : '<p class="source">Apple Watch</p><h2>No workouts to review</h2><p>Reviewed workouts appear in History.</p>'
      }
    </section>
    <section class="record">
      <div><h2>Record a session</h2><p>Log the training you did without your watch.</p></div>
      <button class="btn" data-action="manual">Record manually</button>
    </section>
  </div>
  <section class="log" aria-labelledby="recent-heading">
    <div class="log-head"><h2 id="recent-heading">Recent sessions</h2><button class="text-btn" data-action="navigate" data-view="history">View history</button></div>
    ${logList(history.slice(0, 3))}
  </section>`;
}

function history() {
  return `<div class="page-head"><h1 tabindex="-1">History</h1><p>Saved sessions and their sources.</p></div>
    <section aria-label="Saved sessions">${logList(projectLog(workoutLog).history)}</section>`;
}

function sessionFields(record) {
  return `<fieldset>
    <legend>Session</legend>
    <div class="fields session-fields">
      <label class="field"><span>Activity</span><select name="activity">
        ${Object.entries(activities)
          .map(
            ([value, label]) =>
              `<option value="${value}"${(record?.activity ?? 'strength') === value ? ' selected' : ''}>${label}</option>`,
          )
          .join('')}
      </select></label>
      <label class="field time-field"><span>Start time (UTC−07)</span><input required name="start" type="datetime-local" value="${localInput(record?.startedAt ?? demoDate)}"></label>
      <label class="field"><span>Minutes</span><input name="duration" type="number" min="1" step="1" inputmode="numeric" value="${text(record?.durationMinutes)}"></label>
    </div>
  </fieldset>`;
}

function exerciseRow(exercise = {}) {
  const n = ++exerciseSequence;
  const row = document.createElement('div');
  row.className = 'exercise';
  row.innerHTML = `<label class="field exercise-name"><span>Exercise</span><input name="exercise-name" id="exercise-${n}" type="text" list="exercise-examples" placeholder="e.g. Bench press" value="${text(exercise.name)}"></label>
    <label class="field"><span>Load (kg)</span><input name="exercise-load" type="number" min="0" step="any" inputmode="decimal" value="${text(exercise.loadKg)}"></label>
    <label class="field"><span>Reps</span><input name="exercise-reps" type="number" min="1" step="1" inputmode="numeric" value="${text(exercise.reps)}"></label>
    <button type="button" class="remove" data-action="remove-exercise" aria-label="Remove exercise">Remove</button>`;
  return row;
}

function editor() {
  const record = page.id ? item(page.id) : null;
  const isWatch = record?.origin === 'apple-watch';
  const copy = {
    manual: ['Record a session', 'Save session', 'Today', 'today'],
    review: ['Review workout', 'Save to history', 'Today', 'today'],
    correct: ['Correct session', 'Save correction', 'Session', 'detail'],
  }[page.view];
  return `<div class="page-head editor-head">
    <button class="text-btn" data-action="back">Back to ${copy[2].toLowerCase()}</button>
    <h1 tabindex="-1">${copy[0]}</h1>
  </div>
  <div class="editor-grid">
    <aside class="context" aria-label="Session context">
      ${
        isWatch
          ? `<h2>Watch recording</h2><p>Add the details you remember.</p>${metadata(record)}`
          : '<h2>Manual entry</h2><p>Record what you did. Leave any numbers you don’t remember blank.</p>'
      }
    </aside>
    <form id="session-form" class="workout-form">
      ${isWatch ? '' : sessionFields(record)}
      <fieldset>
        <legend>Exercises</legend>
        <p class="fieldset-help">Add only the exercises you did. Load and reps are optional.</p>
        <div id="exercise-list" class="exercise-list"></div>
        <datalist id="exercise-examples">
          <option value="Bench press"></option><option value="Goblet squat"></option>
          <option value="Seated row"></option><option value="Lat pulldown"></option>
        </datalist>
        <button type="button" class="btn btn-secondary" data-action="add-exercise">Add exercise</button>
      </fieldset>
      <fieldset class="feelings">
        <legend>How did it feel?</legend>
        <div class="feeling-options">
          ${Object.entries(feelings)
            .map(
              ([value, label], n) => `<span class="feeling-choice">
            <input type="radio" name="feeling" id="feeling-${n}" value="${value}"${(record?.feeling ?? '') === value ? ' checked' : ''}>
            <label for="feeling-${n}">${label}</label>
          </span>`,
            )
            .join('')}
        </div>
      </fieldset>
      <p id="form-error" class="error" role="alert" hidden></p>
      <div class="actions">
        <button class="btn" type="submit">${copy[1]}</button>
        <button class="btn btn-secondary" type="button" data-action="back">Cancel</button>
      </div>
    </form>
  </div>`;
}

function detail() {
  const record = item(page.id);
  return `<div class="page-head detail-head">
    <button class="text-btn" data-action="navigate" data-view="history">Back to history</button>
    <h1 tabindex="-1">${activities[record.activity]}</h1>
  </div>
  <div class="detail-grid">
    <aside class="context" aria-label="Session details">
      <h2>Session details</h2>${metadata(record)}
    </aside>
    <section class="detail-sheet" aria-labelledby="details-title">
      <h2 id="details-title">Exercises and effort</h2>
      ${record.origin === 'apple-watch' ? '<p class="detail-note">The watch recorded the session. Exercise details and effort come from your log.</p>' : ''}
      ${
        record.exercises.length
          ? `<ul>${record.exercises
              .map((exercise) => {
                const load = exercise.loadKg == null ? 'Load not logged' : exercise.loadKg + ' kg';
                const reps = exercise.reps == null ? 'Reps not logged' : exercise.reps + ' reps';
                return `<li><strong>${text(exercise.name)}</strong><span class="numbers">${load} / ${reps}</span></li>`;
              })
              .join('')}</ul>`
          : '<p class="detail-note">No exercises logged.</p>'
      }
      <p>Effort: <strong>${feelings[record.feeling ?? '']}</strong></p>
      ${record.correctionCount ? `<p class="detail-note">Corrected ${record.correctionCount === 1 ? 'once' : record.correctionCount + ' times'}.</p>` : ''}
      <div class="actions"><button class="btn" data-action="correct" data-id="${text(record.id)}">Correct session</button></div>
    </section>
  </div>`;
}

function render(focus = true) {
  const showEditor = ['manual', 'review', 'correct'].includes(page.view);
  const homeTab = ['today', 'review', 'manual'].includes(page.view) ? 'today' : 'history';
  document.querySelectorAll('nav button').forEach((button) => {
    if (button.dataset.view === homeTab) button.setAttribute('aria-current', 'page');
    else button.removeAttribute('aria-current');
  });
  main.innerHTML =
    (notice ? `<p class="notice" role="status">${text(notice)}</p>` : '') +
    (showEditor ? editor() : { today, history, detail }[page.view]());
  if (showEditor) {
    const list = document.querySelector('#exercise-list');
    const exercises = page.id ? item(page.id).exercises : [];
    if (exercises.length) exercises.forEach((exercise) => list.append(exerciseRow(exercise)));
    else list.append(exerciseRow());
  }
  if (focus) {
    window.scrollTo(0, 0);
    main.querySelector('h1').focus({ preventScroll: true });
  }
}

function show(view, id, message = '') {
  page = { view, id, version: id ? item(id)?.revision : null };
  notice = message;
  render();
}

function back() {
  if (page.view === 'correct') show('detail', page.id);
  else show('today');
}

document.addEventListener('click', (event) => {
  const button = event.target.closest('button[data-action]');
  if (!button) return;
  const { action, view, id } = button.dataset;
  if (action === 'navigate') show(view);
  else if (action === 'back') back();
  else if (['manual', 'review', 'detail', 'correct'].includes(action)) show(action, id);
  else if (action === 'add-exercise') {
    const row = exerciseRow();
    document.querySelector('#exercise-list').append(row);
    row.querySelector('input').focus();
  } else if (action === 'remove-exercise') {
    const row = button.closest('.exercise');
    const focusTarget =
      row.nextElementSibling?.querySelector('input') ??
      row.previousElementSibling?.querySelector('input') ??
      document.querySelector('[data-action="add-exercise"]');
    row.remove();
    focusTarget.focus();
  }
});

function optionalNumber(value) {
  return value === '' ? null : Number(value);
}

function showError(message, input) {
  const error = document.querySelector('#form-error');
  error.textContent = message;
  error.hidden = false;
  if (input) {
    input.setAttribute('aria-invalid', 'true');
    input.setAttribute('aria-describedby', 'form-error');
    input.focus();
  } else {
    error.tabIndex = -1;
    error.focus();
  }
}

main.addEventListener('submit', (event) => {
  const form = event.target;
  if (form.id !== 'session-form') return;
  event.preventDefault();
  form.querySelectorAll('[aria-invalid="true"]').forEach((input) => {
    input.removeAttribute('aria-invalid');
    input.removeAttribute('aria-describedby');
  });
  document.querySelector('#form-error').hidden = true;
  const fields = new FormData(form);
  const exercises = [];
  for (const row of form.querySelectorAll('.exercise')) {
    const input = row.querySelector('[name=exercise-name]');
    const name = input.value.trim();
    const loadKg = optionalNumber(row.querySelector('[name=exercise-load]').value);
    const reps = optionalNumber(row.querySelector('[name=exercise-reps]').value);
    if (!name && loadKg == null && reps == null) continue;
    if (!name) {
      showError('Name the exercise or clear its load and reps.', input);
      return;
    }
    exercises.push({ name, loadKg, reps });
  }
  const payload = { exercises, feeling: fields.get('feeling') || null };
  if (fields.has('activity')) {
    const start = fields.get('start');
    payload.activity = fields.get('activity');
    payload.startedAt = start.length === 16 ? start + ':00-07:00' : start + '-07:00';
    payload.durationMinutes = optionalNumber(fields.get('duration'));
  }
  const commandId = 'demo-command-' + ++commandSequence;
  const kind = page.view === 'manual' ? 'save-manual' : page.view;
  const revision = page.version;
  const command = {
    kind,
    commandId,
    sessionId: page.id ?? 'demo-session-' + commandSequence,
    payload,
  };
  if (revision != null) command.expectedRevision = revision;
  const result = apply(workoutLog, command);
  if (!result.ok) {
    showError(result.error.message);
    return;
  }
  workoutLog = result.state;
  show('detail', result.sessionId, kind === 'correct' ? 'Correction saved.' : 'Session saved.');
});

render(false);
