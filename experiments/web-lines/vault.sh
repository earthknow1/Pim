#!/bin/sh
# A note folder for Obsidian with one empty note, opened in the editor: vault.sh <folder>.
set -eu
case "$(sysctl -n hw.model)" in VirtualMac*) ;; *) echo "Only for a virtual Mac that nobody works on."; exit 2 ;; esac
vault=$1
settings="$HOME/Library/Application Support/obsidian"
mkdir -p "$vault/.obsidian" "$settings"
: > "$vault/Note.md"
echo '{"showInlineTitle": false, "spellcheck": false, "livePreview": true, "promptDelete": false}' \
  > "$vault/.obsidian/app.json"
cat > "$vault/.obsidian/workspace.json" <<'J'
{
  "main": {
    "id": "0000000000000001", "type": "split", "direction": "vertical",
    "children": [{
      "id": "0000000000000002", "type": "tabs",
      "children": [{
        "id": "0000000000000003", "type": "leaf",
        "state": {
          "type": "markdown", "title": "Note",
          "state": {"file": "Note.md", "mode": "source", "source": false}
        }
      }]
    }]
  },
  "active": "0000000000000003",
  "lastOpenFiles": ["Note.md"]
}
J
cat > "$settings/obsidian.json" <<J
{"vaults": {"0123456789abcdef": {"path": "$vault", "ts": 1766620800000, "open": true}}, "updateDisabled": true}
J
