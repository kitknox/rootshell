package hook

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"
	"time"
)

// agyTranscriptTail bounds how much of the transcript a Stop hook reads.
const agyTranscriptTail = 256 << 10

// agyPayload is the Antigravity CLI hook input; its keys are camelCase.
type agyPayload struct {
	ConversationID     string   `json:"conversationId"`
	Cwd                string   `json:"cwd"`
	WorkspacePaths     []string `json:"workspacePaths"`
	TranscriptPath     string   `json:"transcriptPath"`
	HookEventName      string   `json:"hookEventName"`
	TerminationReason  string   `json:"terminationReason"`
	ContinuationActive bool     `json:"continuationActive"`
	// protojson may omit false, so only an explicit false means busy.
	FullyIdle *bool `json:"fullyIdle"`
}

// parseAntigravity handles Stop only: agy has no permission or notification
// hook, so the terminal's visible-state detector owns its blocked alerts.
func parseAntigravity(data []byte) (*Event, error) {
	var p agyPayload
	if err := json.Unmarshal(data, &p); err != nil {
		return nil, fmt.Errorf("hook: bad payload: %w", err)
	}
	if p.HookEventName != "Stop" || p.ContinuationActive {
		return nil, ErrIgnore
	}
	e := &Event{Agent: string(Antigravity), AgentName: "Antigravity", SessionID: p.ConversationID, Cwd: p.Cwd}
	switch p.TerminationReason {
	case "NO_TOOL_CALL", "TERMINAL_STEP_TYPE":
		// Background commands or tasks are still running; not finished yet.
		if p.FullyIdle != nil && !*p.FullyIdle {
			return nil, ErrIgnore
		}
		e.Status = "done"
	case "ERROR", "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED":
		e.Status = "failed"
	default:
		return nil, ErrIgnore
	}
	if e.Cwd == "" && len(p.WorkspacePaths) > 0 {
		e.Cwd = p.WorkspacePaths[0]
	}
	reply := lastAgyResponse(p.TranscriptPath)
	e.Body = Summarize(reply, MaxBody)
	// Without a transcript nothing identifies the turn, so each Stop is its own event.
	salt := fmt.Sprintf("now:%d", time.Now().UnixNano())
	if st, err := os.Stat(p.TranscriptPath); err == nil {
		salt = fmt.Sprintf("mtime:%d", st.ModTime().UnixNano())
	}
	finish(e, "Stop", salt)
	return e, nil
}

// lastAgyResponse returns the content of the current turn's last model reply
// that made no tool calls, or "" when there is none or it cannot be read.
func lastAgyResponse(path string) string {
	if path == "" {
		return ""
	}
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return ""
	}
	offset := max(st.Size()-agyTranscriptTail, 0)
	raw, err := io.ReadAll(io.NewSectionReader(f, offset, st.Size()-offset))
	if err != nil {
		return ""
	}
	lines := bytes.Split(raw, []byte("\n"))
	if offset > 0 && len(lines) > 0 {
		lines = lines[1:] // partial first line
	}
	for i := len(lines) - 1; i >= 0; i-- {
		var step struct {
			Type      string          `json:"type"`
			Content   string          `json:"content"`
			ToolCalls json.RawMessage `json:"tool_calls"`
		}
		if json.Unmarshal(lines[i], &step) != nil {
			continue
		}
		if step.Type == "USER_INPUT" {
			return "" // never report an earlier turn's reply
		}
		if step.Type != "PLANNER_RESPONSE" {
			continue
		}
		if len(step.ToolCalls) > 0 && string(step.ToolCalls) != "null" && string(step.ToolCalls) != "[]" {
			continue
		}
		if s := strings.TrimSpace(step.Content); s != "" {
			return s
		}
	}
	return ""
}
