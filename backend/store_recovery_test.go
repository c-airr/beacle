package main

import (
	"os"
	"path/filepath"
	"testing"

	"beacle/shared"
)

func TestStoreRecoversVPSRegistry(t *testing.T) {
	for _, missing := range []bool{false, true} {
		name := "corrupt"
		if missing {
			name = "missing"
		}
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			store, err := NewStore(dir)
			if err != nil {
				t.Fatal(err)
			}
			vps := store.AdoptVPS("keep", "token", "My VPS", "100.64.0.5", "my-vps", "test")
			removed := store.CreateVPS("Remove me", "removed", "100.64.0.6")
			store.DeleteVPS(removed.VPS.ID)
			if missing {
				err = os.Remove(store.path)
			} else {
				err = os.WriteFile(store.path, []byte(`{"vps":`), 0o600)
			}
			if err != nil {
				t.Fatal(err)
			}
			recovered, err := NewStore(dir)
			if err != nil {
				t.Fatal(err)
			}
			got := recovered.FindByToken(vps.AgentToken)
			if got == nil || got.VPS.ID != vps.VPS.ID || got.VPS.Name != vps.VPS.Name {
				t.Fatal("VPS identity missing after recovery")
			}
			if recovered.GetVPS(removed.VPS.ID) != nil {
				t.Fatal("recovery brought back a deleted VPS")
			}
			if _, _, err := readStateFile(store.path); err != nil {
				t.Fatalf("primary registry was not restored: %v", err)
			}
			srv := &Server{store: recovered}
			connected, ack, err := srv.registerAgent(
				shared.RegisterRequest{VPSID: vps.VPS.ID},
				vps.VPS.Host, vps.AgentToken, got,
			)
			if err != nil || connected.VPS.Status != shared.VPSOnline ||
				ack.VPSID != vps.VPS.ID || ack.Token != vps.AgentToken ||
				len(srv.rejoins.list()) != 0 {
				t.Fatalf("known agent could not reconnect normally: %v", err)
			}
		})
	}
}

func TestStoreSeedsBackupForExistingRegistry(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "state.json")
	const legacy = `{"vps":{"existing":{"vps":{"id":"existing","name":"Existing VPS","tags":["prod"]},"agent_token":"test-token"}}}`
	if err := os.WriteFile(path, []byte(legacy), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := NewStore(dir); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	reopened, err := NewStore(dir)
	if err != nil {
		t.Fatal(err)
	}
	got := reopened.FindByToken("test-token")
	if got == nil || got.VPS.ID != "existing" || got.VPS.Name != "Existing VPS" ||
		len(got.VPS.Tags) != 1 || got.VPS.Tags[0] != "prod" {
		t.Fatal("backup did not preserve the existing VPS entry")
	}
}

func TestStoreRefusesToReplaceUnreadableRegistryWithoutBackup(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "state.json")
	broken := `{"vps":`
	if err := os.WriteFile(path, []byte(broken), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := NewStore(dir); err == nil {
		t.Fatal("started with corrupt registry and no backup")
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != broken {
		t.Fatal("unreadable registry was overwritten")
	}
}
