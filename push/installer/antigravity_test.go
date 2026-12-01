package installer

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestAgyInstallKeepsOtherNamedHooks(t *testing.T) {
	path := setupHome(t, Agy, "")
	if want := filepath.Join(os.Getenv("HOME"), ".gemini", "config", "hooks.json"); path != want {
		t.Fatalf("path %s, want %s", path, want)
	}
	other := `{"lint": {"PostToolUse": [{"matcher": "run_command", "hooks": [{"command": "./lint.sh", "timeout": 5}]}]}}`
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(other), 0o644); err != nil {
		t.Fatal(err)
	}
	before := parse(t, path)

	res, err := Install(Agy, false)
	if err != nil || !res.Changed {
		t.Fatalf("install: %+v %v", res, err)
	}
	doc := parse(t, path)
	if !reflect.DeepEqual(doc["lint"], before["lint"]) {
		t.Fatalf("other hook changed: %v", doc["lint"])
	}
	stop := doc[AgyHookName].(map[string]any)["Stop"].([]any)[0].(map[string]any)
	if stop["command"] != "rootshell-notify hook --agent agy" || stop["type"] != "command" || stop["timeout"] != float64(HookTimeout) {
		t.Fatalf("entry %v", stop)
	}
	if st, _ := os.Stat(path); st.Mode().Perm() != 0o644 {
		t.Fatalf("mode %v", st.Mode().Perm())
	}
	if raw, _ := os.ReadFile(path + ".bak"); string(raw) != other {
		t.Fatalf("backup %q", raw)
	}
	if st, _ := GetStatus(Agy, false); !st.Installed || st.Outdated {
		t.Fatalf("status %+v", st)
	}
	if res, _ := Install(Agy, false); res.Changed {
		t.Fatal("reinstall changed the file")
	}

	if res, err := Uninstall(Agy, false); err != nil || !res.Changed {
		t.Fatalf("uninstall: %+v %v", res, err)
	}
	if doc := parse(t, path); !reflect.DeepEqual(doc, before) {
		t.Fatalf("uninstall left %v", doc)
	}
	if raw, _ := os.ReadFile(path + ".bak"); string(raw) != other {
		t.Fatal("backup overwritten")
	}
	if res, _ := Uninstall(Agy, false); res.Changed {
		t.Fatal("second uninstall changed the file")
	}
}

func TestAgyRefreshesOutdatedEntry(t *testing.T) {
	path := setupHome(t, Agy, "")
	os.MkdirAll(filepath.Dir(path), 0o700)
	old := `{"rootshell-push": {"Stop": [{"type": "command", "command": "rootshell-notify hook --agent agy", "timeout": 30}]}}`
	if err := os.WriteFile(path, []byte(old), 0o600); err != nil {
		t.Fatal(err)
	}
	if st, _ := GetStatus(Agy, false); st.Installed || !st.Outdated {
		t.Fatalf("status %+v", st)
	}
	if res, err := Install(Agy, false); err != nil || !res.Changed {
		t.Fatalf("install: %+v %v", res, err)
	}
	if st, _ := GetStatus(Agy, false); !st.Installed {
		t.Fatalf("status %+v", st)
	}
}

func TestAgyProjectPath(t *testing.T) {
	p, _ := Path(Agy, true)
	if p != filepath.Join(".agents", "hooks.json") {
		t.Fatal(p)
	}
	if tool, err := ParseTool("agy"); err != nil || tool.Name() != "Antigravity" {
		t.Fatal(tool, err)
	}
}

func TestAgyRefreshKeepsUserDisable(t *testing.T) {
	path := setupHome(t, Agy, "")
	os.MkdirAll(filepath.Dir(path), 0o700)
	disabled := `{"rootshell-push": {"enabled": false, "Stop": [{"type": "command", "command": "rootshell-notify hook --agent agy", "timeout": 10}]}}`
	if err := os.WriteFile(path, []byte(disabled), 0o600); err != nil {
		t.Fatal(err)
	}
	if st, _ := GetStatus(Agy, false); !st.Installed {
		t.Fatalf("disabled current entry reported %+v", st)
	}
	if res, _ := Install(Agy, false); res.Changed {
		t.Fatal("refresh rewrote a current disabled entry")
	}
	outdated := `{"rootshell-push": {"enabled": false, "Stop": [{"command": "rootshell-notify hook --agent agy", "timeout": 30}]}}`
	if err := os.WriteFile(path, []byte(outdated), 0o600); err != nil {
		t.Fatal(err)
	}
	if res, err := Install(Agy, false); err != nil || !res.Changed {
		t.Fatalf("install: %+v %v", res, err)
	}
	entry := parse(t, path)[AgyHookName].(map[string]any)
	if entry["enabled"] != false || entry["Stop"].([]any)[0].(map[string]any)["timeout"] != float64(HookTimeout) {
		t.Fatalf("entry %v", entry)
	}
}

func TestNullHookFileIsAnErrorNotAPanic(t *testing.T) {
	for _, tool := range []Tool{Agy, ClaudeCode, Codex} {
		path := setupHome(t, tool, "")
		os.MkdirAll(filepath.Dir(path), 0o700)
		if err := os.WriteFile(path, []byte("null\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := Install(tool, false); err == nil {
			t.Fatalf("%s: install accepted a null root", tool)
		}
		if _, err := GetStatus(tool, false); err == nil {
			t.Fatalf("%s: status accepted a null root", tool)
		}
		if raw, _ := os.ReadFile(path); string(raw) != "null\n" {
			t.Fatalf("%s: file rewritten to %q", tool, raw)
		}
	}
}
