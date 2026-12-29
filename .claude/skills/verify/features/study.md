# Study and Daily Review

Use the isolated launch and cleanup instructions in the verification skill. Start with a staged book and a saved note. Keep the original book hash and inspect the sidecar after each save.

## Check My Words

- Select a long passage and choose **Study → Check My Words**. Type immediately. Compare the value of `honest-check-draft-input` with the draft in `learning.json`. Repeat with just a question, then reopen it from **Unfinished**.
- Click `honest-check-compare-button` and mark `honest-check-clause-0`. Check the count and checkbox state after switching to **Passage** and back. Press End. The final part should appear while the editor and **Keep** stay in place.
- Use `honest-check-run-button` only in the isolated test host. With no provider, check for the reason and the offline checklist. With a fake result, switch between **Compare** and **Feedback**. A new passage must start with an independent question and checklist.
- Use `honest-check-keep-button`, then save. Verify the question, body and location in `notes.md` and the removal of only that draft from `learning.json`. Repeated lines on other pages should keep their drafts.
- Test a repeated phrase on a single PDF page and within one Markdown or EPUB section. Select each copy in turn with `select-quote` and `--occurrence`. Write different drafts and reopen the book. Check the draft text and use the location beside it to jump to the exact copy. Check the flash in the book and return with **Back to my draft**. Repeat the jump from a saved note in Daily Review.

## Wrap Up Chapter

- Open **Study → Wrap Up Chapter**. Type without clicking first. Select **Compare** and check the recall alongside saved notes and highlights. Select a highlight, check the book position and use the return control. Repeat offline. With no annotations, check the empty state.
- With three saved notes, click `chapter-wrap-pair-button`. Compare the First and Second previews with the notes on disk. Expand a long note using `chapter-wrap-first-disclosure` or `chapter-wrap-second-disclosure`. The editor `chapter-wrap-synthesis-input` should have focus on entry.
- Type a connection. Use `chapter-wrap-second-note` to change the second note, write something different and change back. Each pair should show its own draft. Save one with `chapter-wrap-save-synthesis-button` and ⌘S. Compare both excerpts on screen with the two IDs in `notes.md` and `synthesisLinks` in `learning.json`.
- Reopen Wrap Up Chapter in the same window and again after relaunch. Check the unfinished pair returns. With only one note and no other books, check that no single-source connection can be saved.

## Returning to a book

- Use **Study → Show Re-entry Cue** in the test host. Automatic tips are off. With two notes on the same page, check that the more recently edited note disappears from the margin. The other note and the text column should stay put.
- Choose **Recall my note** and type directly into `reentry-recall-input`. Check the starting question or passage against the selected note. Choose **Show my note**. Compare each column with the original text. On a long comparison, use End, Home and Page Down to check that the text scrolls and the actions stay visible.
- Choose **Go to line**. Check that the cue closes, both margin notes return and the source is in view. Save and reopen the scratch book. Confirm the draft is attached to the same note ID in the drafts of `learning.json`. Repeat with another note and verify that the responses stay separate. Try **In my words** to check that the typed response reaches Check My Words.
- Choose **Guess, then read**. Type immediately and click **Hold my guess**. Compare the saved question and answer in the traveling guess with the first prompt and your text. Use **Put away** to remove it. Verify book hashes after saving.

## Daily Review

- Open **Study → Daily Review…** with `$RV menu Study "Daily Review…"`. With nothing due, look for "Nothing else due today". Use a test fixture with due cards to exercise the rest of the flow.
- An ordinary note without a question should show its source line. A saved question or a cached scenario takes precedence. The original answer should stay hidden.
- Click `review-recall-input`, type a few words and select **Shaky**. The choice should be visible in light and dark appearance. Check that **Another setting** disappears while answering. **View source line** and **Back to review** should preserve the response.
- Click `review-reveal-button`. Both texts should be readable. With a long answer, use `$RV key end`, `$RV key home` and `$RV key pagedown` in the focused reading area. The window size and the four grade positions should stay put.
- For a word, type directly into `review-cloze-input` and press Return. A wrong word should offer **I meant the same thing**. Try it and grade the word. Check that the false lapse did not add an extra turn.
- Include a word with an unrelated first lookup and a repeated word in a later sentence. The cue should blank both occurrences. In the accessibility tree, each blank reads “blank”. Check that **View source line** uses the matching lookup. With no usable sentence, look for a saved meaning or explanation. If both are missing, choose **Show word** and verify that the schedule stays unchanged until grading.
- Try `review-grade-forgot` followed by **Leave for tomorrow**. Check the card in the scratch package's `learning.json` for the new date and retry flag. With `review-grade-good`, check the chosen grade and next date. Finish with `$RV verify-books` and cleanup.
- Exercise queue changes and interrupted grades with the isolated tests in `LearningIntegrationTests`, `ReviewWindowTests`, and `ReviewPersistenceTests`. A new due item must wait for the current answer. A failed grade should leave the answer and grade buttons available without a return date. **Reload list** reads the latest schedule without committing the failed grade.
- While a draft is visible, change its note body in the scratch package. Try to grade it. Check that the old schedule and the new text are intact, the draft is selectable and the grade buttons are gone. Choose **Reload review** and reveal the new answer. Grade it, save again and check that the edited note is the only copy with that ID.

## Automated examples

`Scripts/apptest.sh -only-testing:ReaderAppTests/ReviewWindowTests -only-testing:ReaderAppTests/LearningIntegrationTests` checks a long answer at minimum size, slow alternative prompts during a draft, a fake rubric check, chapter recall, return after time away, grading, and vault storage.
