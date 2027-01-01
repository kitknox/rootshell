package hook

import (
	"encoding/json"
	"fmt"
	"strings"
)

// grokPayload is the Grok CLI hook input. Grok also sends Claude Code's
// snake_case spelling of some keys; these are the ones it always sends.
type grokPayload struct {
	SessionID            string          `json:"sessionId"`
	PromptID             string          `json:"promptId"`
	Cwd                  string          `json:"cwd"`
	HookEventName        string          `json:"hookEventName"`
	Reason               string          `json:"reason"`
	StopHookActive       bool            `json:"stopHookActive"`
	LastAssistantMessage string          `json:"lastAssistantMessage"`
	NotificationType     string          `json:"notificationType"`
	Message              string          `json:"message"`
	Timestamp            string          `json:"timestamp"`
	SubagentType         string          `json:"subagentType"`
	ToolName             string          `json:"toolName"`
	ToolUseID            string          `json:"toolUseId"`
	ToolInput            json.RawMessage `json:"toolInput"`
}

func parseGrok(data []byte) (*Event, error) {
	var p grokPayload
	if err := json.Unmarshal(data, &p); err != nil {
		return nil, fmt.Errorf("hook: bad payload: %w", err)
	}
	if p.SubagentType != "" {
		return nil, ErrIgnore
	}
	e := &Event{Agent: string(Grok), AgentName: "Grok", SessionID: p.SessionID, Cwd: p.Cwd}
	salt := p.PromptID
	switch p.HookEventName {
	case "stop":
		// Quitting sends one more, with the reason "shutdown".
		if p.StopHookActive || p.Reason != "end_turn" {
			return nil, ErrIgnore
		}
		e.Status = "done"
		e.Body = Summarize(p.LastAssistantMessage, MaxBody)
	case "stop_failure":
		e.Status = "failed"
		e.Body = Summarize(p.LastAssistantMessage, MaxBody)
	case "notification":
		// idle_prompt follows every turn, which its stop already reported.
		if p.NotificationType != "permission_prompt" && p.NotificationType != "elicitation_dialog" {
			return nil, ErrIgnore
		}
		e.Status = "blocked"
		e.Body = Summarize(p.Message, MaxBody)
		salt = p.NotificationType + "|" + p.Timestamp
	case "pre_tool_use":
		if p.ToolName != "ask_user_question" && p.ToolName != "AskQuestion" {
			return nil, ErrIgnore
		}
		e.Status = "blocked"
		if e.Body = Summarize(grokQuestion(p.ToolInput), MaxBody); e.Body == "" {
			e.Body = "Grok is asking you a question"
		}
		salt = "ask|" + p.ToolUseID
	default:
		return nil, ErrIgnore
	}
	if salt == "" {
		salt = p.Timestamp
	}
	finish(e, p.HookEventName, salt)
	return e, nil
}

// grokQuestion is the first question, spelled as either toolset does.
func grokQuestion(raw json.RawMessage) string {
	var in struct {
		Questions []struct {
			Prompt   string `json:"prompt"`
			Question string `json:"question"`
		} `json:"questions"`
	}
	if json.Unmarshal(raw, &in) != nil || len(in.Questions) == 0 {
		return ""
	}
	if s := strings.TrimSpace(in.Questions[0].Prompt); s != "" {
		return s
	}
	return strings.TrimSpace(in.Questions[0].Question)
}

// GrokEvent names the entry of Grok's own hook that reports what the Claude
// Code hook was given, or "" when none does. A question is its tool call there
// and a notification here.
func GrokEvent(data []byte) string {
	var p grokPayload
	if json.Unmarshal(data, &p) != nil {
		return ""
	}
	switch {
	case p.HookEventName == "stop":
		return "Stop"
	case p.NotificationType == "elicitation_dialog":
		return "PreToolUse"
	case p.NotificationType == "permission_prompt":
		return "Notification"
	}
	return ""
}
