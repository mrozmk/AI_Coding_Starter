# E1 — Reading list

## E1-1 — Add a book
> Size M (4) · Scope CORE · Depends on — · Traces R-1, FL-1.A1
**Summary:** A reader adds a book to their list.
**Goal:** readers can collect the books they want to read.
**In scope:** adding a book by title and author.
**Out of scope:** importing lists from other services.
**Mockups:** `.agents/specs/design/Ready/reading/List.html`
### Acceptance criteria
- **E1-1.AC1** — Given a signed-in reader, when they add a book by title and author, then the book shows on their list.

## E1-2 — Mark a book as read
> Size M (4) · Scope MUST · Depends on E1-1 · Traces R-2, R-5, FL-1.A2, FL-1.A3
**Summary:** A reader marks a book on their list as read and rates it.
**Goal:** readers see which books they have finished and how they liked them.
**In scope:** marking a book as read, showing that state and rating a finished book.
**Out of scope:** reading statistics.
**Mockups:** .agents/specs/design/Ready/reading/Book.html, .agents/specs/design/Ready/reading/List.html
### Acceptance criteria
- **E1-2.AC1** — Given a book on the list, when the reader marks it as read, then the book shows a read badge.
- **E1-2.AC2** — Given a book marked as read, when the list is saved, then the read date is stored.
- **E1-2.AC3** — Given a book marked as read, when the reader rates it, then a rating from 1 to 5 stars is shown.
- **E1-2.AC4** — Given the read date cannot be saved, when the reader marks a book as read, then an error message says the change was not saved.

## E1-3 — Private lists
> Size M (4) · Scope MUST · Depends on E1-1 · Traces R-3
**Summary:** A reading list is visible only to its owner.
**Goal:** no reader sees another reader's list.
**In scope:** the visibility check on every list view.
**Out of scope:** sharing of any kind.
### Acceptance criteria
- **E1-3.AC1** — Given a list owned by one reader, when another reader opens it, then access is refused.

## E1-4 — Export the list
> Size M (4) · Scope COULD · Depends on E1-1 · Traces R-4, FL-2.A1
**Summary:** A reader exports their reading list as a CSV file.
**Goal:** readers can take their list to other tools.
**In scope:** a CSV export of every book on the list.
**Out of scope:** other file formats.
### Acceptance criteria
- **E1-4.AC1** — Given a list, when the reader chooses Export, then a CSV file with every book downloads.
