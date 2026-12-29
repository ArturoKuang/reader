# Study and Daily Review

Use the isolated launch and cleanup instructions in the verification skill. Start with a staged book and a saved note. Keep the original book hash and inspect the sidecar after each save.

## Wrap Up Chapter

- Open **Study → Wrap Up Chapter**. Type without clicking first. Select **Compare** and check the recall alongside saved notes and highlights. Select a highlight, check the book position and use the return control. Repeat offline. With no annotations, check the empty state.
- With three saved notes, click `chapter-wrap-pair-button`. Compare the First and Second previews with the notes on disk. Expand a long note using `chapter-wrap-first-disclosure` or `chapter-wrap-second-disclosure`. The editor `chapter-wrap-synthesis-input` should have focus on entry.
- Type a connection. Use `chapter-wrap-second-note` to change the second note, write something different and change back. Each pair should show its own draft. Save one with `chapter-wrap-save-synthesis-button` and ⌘S. Compare both excerpts on screen with the two IDs in `notes.md` and `synthesisLinks` in `learning.json`.
- Reopen Wrap Up Chapter in the same window and again after relaunch. Check the unfinished pair returns. With only one note and no other books, check that no single-source connection can be saved.

## Daily Review

- Open **Study → Daily Review…** with `$RV menu Study "Daily Review…"`. With nothing due, look for "Nothing else due today". Use a test fixture with due cards to exercise the rest of the flow.
- An ordinary note without a question should show its source line. A saved question or a cached scenario takes precedence. The original answer should stay hidden.
- Click `review-recall-input`, type a few words and select **Shaky**. The choice should be visible in light and dark appearance. Check that **Another setting** disappears while answering. **View source line** and **Back to review** should preserve the response.
- Click `review-reveal-button`. Both texts should be readable. With a long answer, use `$RV key end`, `$RV key home` and `$RV key pagedown` in the focused reading area. The window size and the four grade positions should stay put.
- For a word, use `review-cloze-input` and Return. A wrong word should offer **I meant the same thing**. Try it and grade the word. Check that the false lapse did not add an extra turn.
- Try `review-grade-forgot` followed by **Leave for tomorrow**. Check the card in the scratch package's `learning.json` for the new date and retry flag. With `review-grade-good`, check the chosen grade and next date. Finish with `$RV verify-books` and cleanup.

## Automated examples

`Scripts/apptest.sh -only-testing:ReaderAppTests/ReviewWindowTests -only-testing:ReaderAppTests/LearningIntegrationTests` checks a long answer at minimum size, slow alternative prompts during a draft, a fake rubric check, chapter recall, return after time away, grading, and vault storage.
