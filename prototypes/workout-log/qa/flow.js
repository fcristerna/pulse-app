const checks = [];
const get = (selector) => document.querySelector(selector);
const all = (selector) => [...document.querySelectorAll(selector)];
const click = (selector) => {
  const control = get(selector);
  if (!control) throw new Error('Missing control ' + selector);
  control.click();
};
const assert = (value, label) => {
  if (!value) throw new Error(label);
  checks.push(label);
};
const heading = () => get('main h1')?.textContent?.trim();
const main = get('main');
const show = (name) => click('nav button[data-view=' + name + ']');
const set = (selector, value) => {
  const control = get(selector);
  if (!control) throw new Error('Missing field ' + selector);
  control.value = value;
  control.dispatchEvent(new Event('input', { bubbles: true }));
};
const submit = () => get('#session-form').requestSubmit();
const fits = () => document.documentElement.scrollWidth <= window.innerWidth + 1;
const capture = async (label) => {
  if (window.webkit?.messageHandlers?.qaCapture) {
    await window.webkit.messageHandlers.qaCapture.postMessage({ label });
  }
};

assert(heading() === 'Today', 'Today shows the sample workout log');
assert(
  Boolean(get('[data-action=review]')) && Boolean(get('[data-action=manual]')),
  'Manual and Watch entry both available in Today',
);
assert(fits(), 'Today has no horizontal overflow');
show('history');
const originalCount = all('.log-row').length;
assert(originalCount === 1, 'One synthetic session in initial history');
show('today');

click('[data-action=manual]');
assert(
  heading() === 'Record a session' && document.activeElement === get('main h1'),
  'Manual editor opens and moves focus to its heading',
);
assert(fits(), 'Manual editor has no horizontal overflow');
set('[name=exercise-load]', '25');
submit();
assert(
  get('#form-error').textContent.includes('Name the exercise') && !get('#form-error').hidden,
  'An exercise without a name shows recovery instructions',
);
assert(
  document.activeElement === get('[name=exercise-name]'),
  'Invalid exercise focuses the field to correct',
);
set('[name=exercise-load]', '');
set('[name=exercise-name]', 'Bench press');
click('[name=feeling][value=steady]');
submit();
assert(
  main.textContent.includes('Session saved.') && main.textContent.includes('Bench press'),
  'Manual workout is saved',
);
assert(
  main.textContent.includes('Load not logged') && main.textContent.includes('Reps not logged'),
  'Blank load and reps remain unknown',
);
assert(
  main.textContent.includes('Steady') && get('.metadata').textContent.includes('Manual'),
  'Manual source and reported effort are visible',
);
assert(fits(), 'Saved manual details have no horizontal overflow');
await capture('manual-saved');
show('today');
assert(
  Boolean(get('[data-action=review]')),
  'Manual save leaves the Watch workout awaiting review',
);

click('[data-action=review]');
assert(
  heading() === 'Review workout' && get('.metadata').textContent.includes('Apple Watch'),
  'Pending Watch workout opens with source',
);
assert(
  !get('[name=start]') && get('.metadata').textContent.includes('65 min'),
  'Watch start and duration are shown without editable fields',
);
assert(fits(), 'Watch editor has no horizontal overflow');
await capture('watch-review');
set('[name=exercise-name]', 'Seated cable row');
click('[name=feeling][value=hard]');
submit();
assert(
  main.textContent.includes('Seated cable row') && main.textContent.includes('Hard'),
  'User details are visible after Watch review',
);
assert(
  get('.metadata').textContent.includes('65 min') &&
    get('.metadata').textContent.includes('Apple Watch'),
  'Review preserves Watch duration and source',
);
show('today');
assert(
  main.textContent.includes('No workouts to review') && Boolean(get('[data-action=manual]')),
  'Reviewed item leaves inbox and manual entry remains',
);
assert(fits(), 'Empty inbox stays usable without overflow');
show('history');
assert(all('.log-row').length === originalCount + 2, 'Both saves reach the same History');
assert(
  all('.log-row').filter((row) => row.textContent.includes('Apple Watch')).length === 1,
  'History contains one reviewed Watch session',
);
assert(fits(), 'History has no horizontal overflow');
await capture('history');

click('[data-action=detail][data-id=watch-strength]');
const originalSummary = get('.metadata').textContent;
click('[data-action=correct]');
assert(heading() === 'Correct session', 'Correction opens from History');
assert(fits(), 'Correction editor has no horizontal overflow');
set('[name=exercise-name]', 'Chest-supported row');
submit();
assert(
  main.textContent.includes('Correction saved.') &&
    main.textContent.includes('Chest-supported row'),
  'Corrected exercise appears in saved details',
);
assert(
  !main.textContent.includes('Seated cable row') && main.textContent.includes('Corrected once.'),
  'Current detail has the corrected entry and one revision marker',
);
assert(
  get('.metadata').textContent === originalSummary,
  'Correction preserves Watch summary exactly',
);
assert(fits(), 'Corrected detail has no horizontal overflow');
await capture('corrected');
show('history');
assert(
  all('.log-row').length === originalCount + 2,
  'Correction keeps the same number of sessions',
);
assert(
  all('.log-row').filter((row) => row.textContent.includes('Apple Watch')).length === 1,
  'Correction keeps one Watch session in History',
);
return { passed: true, checks };
