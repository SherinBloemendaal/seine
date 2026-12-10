# Release notes

Every release has written notes. They show on the GitHub release page and in the app's update window, so they
are for the person who uses Seine, not for whoever reads the commit log.

## Where

`release-notes/<tag>.md`, for example `release-notes/v0.1.0.md`. Write it before the tag is pushed and commit
it with the release commit: the release workflow takes this file as the notes. Without it the workflow falls
back to a list of commit titles, which is not what a release should show.

## Format

English, in at most two sections, in this order. Leave a section out when it has nothing.

```markdown
## New

- **Short name of what is new.** What you can do with it now, in one or two sentences.

## Fixed

- What went wrong and what happens now, in one sentence.
```

- `## New`: each item starts with a bold lead that names the feature, then says what the user can do now.
- `## Fixed`: one plain sentence per fix, from the user's side: what went wrong and what happens now.
- Write to the user ("you"), in plain words. Say what changed, not how it was built.

## Never in the notes

- Commit titles, conventional-commit prefixes or scopes (`feat(kit): ...`).
- "Merge pull request ...", branch names, pull request numbers or who wrote the change.
- The release commit itself, and changes the user does not notice (CI, refactors, tests, docs).
- File, function or type names.
- Em dashes or en dashes.

## Check before tagging

- Every change a user can notice since the previous tag is in the file (`git log <previous>..HEAD`).
- Nothing in it claims more than was built or tried.
