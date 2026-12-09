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
| `.agents/specs/design/Ready/reading/List.html` | 0dde70811005 | target | Reading list | FL-1.A1, FL-1.A2, FL-2.A1, R-3 | empty, error, no-permission |
| `.agents/specs/design/Ready/reading/Book.html` | 0d1eed54e68d | target | Book | FL-1.A2, FL-1.A3, R-3 | error, unread, not rated, no-permission |
| `.agents/specs/design/Ready/reading/History.html` | 037b2ca97fa3 | target | Reading history | FL-1.A2, R-3 | empty, no-permission |
| `.agents/specs/design/Ready/reading/List-v0.html` | 6477be32c204 | variant | Reading list (early draft) | FL-1.A1 | — |
| https://www.figma.com/design/AbC123/Shop?node-id=7-8 | — | target | List privacy | R-3 | — |

### Screen actions

| Screen | Element or action | Maps to |
|---|---|---|
| Reading list | "Add book" form (title, author) | FL-1.A1 |
| Reading list | "Mark as read" button | FL-1.A2 |
| Reading list | "State: mark as read failed" error and "Try again" | FL-1.A2 |
| Reading list | "Read" badge | FL-1.A2 |
| Reading list | book title links to Book, "Reading history" link | FL-1.A2 |
| Reading list | "State: empty list" | FL-1.A1 |
| Reading list | "State: book not added" error and "Try again" | FL-1.A1 |
| Reading list | "Export CSV" button | FL-2.A1 |
| Reading list | "State: export failed" error and "Try again" | FL-2.A1 |
| Reading list | "Only you can see this list", "State: not your list" | R-3 |
| Book | "Read" badge, read-date notice | FL-1.A2 |
| Book | "State: not read yet" notice | FL-1.A2 |
| Book | rating slider (1–5), "Save rating" | FL-1.A3 |
| Book | "State: read, not rated yet" notice | FL-1.A3 |
| Book | "State: rating not saved" error and "Try again" | FL-1.A3 |
| Book | "State: not your book" | R-3 |
| Reading history | read books with badge and read date, title links to Book | FL-1.A2 |
| Reading history | "State: nothing read yet" | FL-1.A2 |
| Reading history | "State: not your history" | R-3 |
| List privacy | private-list notice (no sharing control) | R-3 |
