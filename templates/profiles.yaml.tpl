# Profiles Config for Clash Verge
# 由 scripts/Render-All.ps1 生成；uid 必须和 profiles/ 下的文件名一致。

current: {{UID}}
items:
- uid: Script
  type: script
  name: null
  file: Script.js
  updated: {{UPDATED}}
- uid: {{UID}}
  type: local
  name: {{PROFILE_NAME}}
  file: {{UID}}.yaml
  desc: ''
  selected:
  - name: {{PROXY_GROUP}}
    now: {{ENTRY_GROUP}}
  - name: {{ENTRY_GROUP}}
    now: {{NODE_NAME}}
  - name: {{CLAUDE_GROUP}}
    now: {{ENTRY_GROUP}}
  - name: {{AI_GROUP}}
    now: {{ENTRY_GROUP}}
  updated: {{UPDATED}}
  option:
    script: Script
