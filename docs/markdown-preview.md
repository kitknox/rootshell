# Reviewing Markdown in rootshell

In File Manager, select a Markdown file and choose **More → Preview Markdown**.
The file's context menu also offers **Markdown Preview** in a tab, a split or a
floating pane. **More → Open Markdown File…** opens the system picker. Detected
terminal paths have an **Open Markdown Preview** action.

Preview reads UTF-8 `.md` and `.markdown` files up to 5 MiB. Edit the file in
your usual editor. Local saves refresh the pane, including saves by rename.
SFTP checks metadata every two seconds while visible and periodically rereads
the content. If a connection drops, the pane keeps the last successful render.
If you cancel sign-in or the server rejects it, choose **Reload** to retry.
The menu also offers Find and sharing.

With **Theme-Aware UI** on, the preview follows the selected terminal theme,
including window and tab overrides. With it off, the preview follows the app's
light or dark appearance. Rendering assets are bundled. Relative PNG, JPEG,
GIF and WebP files must be within the document directory and accessible to the
app. Tap a Mermaid diagram to zoom.

The preview supports a sanitized subset of GitHub-style HTML, including centered
headings, linked images, tables, keyboard labels and collapsible details. Scripts,
embedded pages and author styles are blocked. External images show their alt
text. Choose **Load image from …** to request an HTTPS image directly from the
named host, which will see your IP address. Each HTTPS redirect requires a separate tap.

```mermaid
flowchart LR
  Draft --> Review
  Review --> Publish
```

## Comments

Select text or tap a block to comment or highlight. Use **Review** to reply,
resolve, reopen or reattach comments. If an edit removes the original block or
makes it ambiguous, the original quote stays in the review as outdated.
Comments are stored in the app's local data, separately from the Markdown.
Panes showing the same document share comments. Sharing permission applies
only to the pane where you enable it. SFTP reviews are tied to the account
serving the file. Elevated and ordinary sessions keep separate reviews.
**Send…** prepares an editable, single-line paste for a chosen terminal.
Rootshell sends no Return key. **Share…** uses the system share sheet.

## Rootplex

Enable Remote Control in Settings under Multiplexers. In a rootplex terminal
run `rootplex preview PLAN.md --split right`. The document stays on the
terminal host. The server sends private change notifications. On macOS, iOS
and BSD hosts it checks the file's metadata four times a second. Other hosts
watch the parent directory so replacements are detected. Older servers fall
back to conditional downloads.

Comments stay private until you choose **Share Review with Rootplex** from
that preview's menu and confirm. This lets agents targeting the session read
the review, including quoted Markdown, and add comments, reply or resolve them.
**Stop Sharing Review** or closing the pane ends access. Previous recipients
can retain what they already read. Each reopened pane starts private.

Run `rootplex preview list --json` to find a pane, then
`rootplex preview annotations --id ID --open --watch --json` to follow its
unresolved comments. A session-scoped watch stays with the selected preview
when you switch windows. Closing that pane or stopping sharing ends the watch.
