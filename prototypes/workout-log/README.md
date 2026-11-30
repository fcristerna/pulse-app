# Pulse workout log preview

An English prototype of the first workout recording path. The sample Watch workout, history entry, dates and values are synthetic. All edits are in session memory and reset on reload.

Serve the directory with a local static server. The JavaScript modules must load over HTTP. One option from the repository root is:

    python3 -m http.server 8765 --bind 127.0.0.1 --directory prototypes/workout-log

Open http://127.0.0.1:8765/ in a browser.

1. Choose **Record manually**, add an exercise, choose how it felt and save with weights or reps blank.
2. Return to **Today** and choose **Review workout** for the Watch sample. Add what you remember and save it to History.
3. Open a saved session from **History** and choose **Correct session**. Change an exercise and save. The same session shows the correction.

The prototype has no external packages, accounts, data migrations, network write paths or service dependencies. The domain and view are separate modules. Run the domain contract checks with:

    node --test prototypes/workout-log/store.test.mjs

There is no live Health access or durable storage in this preview.
