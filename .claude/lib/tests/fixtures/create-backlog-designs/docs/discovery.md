# Discovery — Reading list

## Flows

### FL-1 — Keep a reading list

**Critical:** yes

- **FL-1.A1** — Add a book
- **FL-1.A2** — Mark as read
- **FL-1.A3** — Rate a book

### FL-2 — Export

**Critical:** no

- **FL-2.A1** — Export the list

## Designs

| Design | sha12 | Status | Screen | Serves | States seen |
|---|---|---|---|---|---|
| `.agents/specs/design/Ready/reading/List.html` | 8967bc43fdcb | target | Reading list | FL-1.A1, FL-1.A2, FL-2.A1 | — |
| `.agents/specs/design/Ready/reading/Book.html` | 3c9c45aef720 | target | Book | FL-1.A2, FL-1.A3 | error |
| `.agents/specs/design/Ready/reading/History.html` | 2363c5e0ad59 | target | Reading history | FL-1.A2 | — |
| `.agents/specs/design/Ready/reading/List-v0.html` | 6477be32c204 | variant | Reading list (early draft) | FL-1.A1 | — |
| https://www.figma.com/design/AbC123/Shop?node-id=7-8 | — | target | List privacy | R-3 | — |

### Screen actions

| Screen | Element or action | Maps to |
|---|---|---|
| Reading list | "Add book" form (title, author) | FL-1.A1 |
| Reading list | "Mark as read" button | FL-1.A2 |
| Reading list | "Read" badge | FL-1.A2 |
| Reading list | "Export CSV" button | FL-2.A1 |
| Book | "Read" badge, read-date notice | FL-1.A2 |
| Book | "State: save failed" error and "Try again" | FL-1.A2 |
| Book | rating slider (1–5), "Save rating" | FL-1.A3 |
| Reading history | read books with badge and read date | FL-1.A2 |
| List privacy | private-list setting | R-3 |
