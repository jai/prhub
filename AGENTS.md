CI modifications require explicit human approval.
The canonical CI workflow is in docs/workflow.md. All changes to it must be explicitly approved by a human.

**Navigation.** One object owns the selected tab and every tab's path: `PRHubNavigation`.
- Views and packages receive a binding. They never keep a path in `@State`. A sheet's own stack is the exception.
- To go somewhere, change that object. Never use `.id(...)`, a reset on appear, or UIKit's controllers.
- A tab keeps its place. A tap on the selected tab goes to its root, then scrolls to the top.
- This wins over older code and over a ticket. If a request needs something else, stop and ask.
- Checklist: `IOS_CONVENTIONS.md` in the lint pack.

## Tests on Jai's Macs

Before you run UI tests, or anything else that controls the screen, on one of Jai's Macs (directly or over SSH), read
`AGENTS.ci.md` in jai/ci (private):
`gh api repos/jai/ci/contents/AGENTS.ci.md -H 'Accept: application/vnd.github.raw'`.
It says which Macs are off limits and how to run Mac UI tests through CI. If you cannot read it, do not run them there.
