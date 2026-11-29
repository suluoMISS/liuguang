set -u
cd ~/t42
rm -f ctl.sock state.json daemon.log
nohup ./liuguang --config ~/t42/config.toml --socket ~/t42/ctl.sock --state-file ~/t42/state.json --backend mock > ~/t42/daemon.log 2>&1 &
PID=$!
echo "$PID" > ~/t42/pid
for i in $(seq 1 60); do [ -S ctl.sock ] && break; sleep 0.25; done
[ -S ctl.sock ] || { echo "FAIL: socket 未出现"; tail -5 daemon.log; exit 1; }
q() { python3 t42-ipc.py ~/t42/ctl.sock "$1" "$2"; }
# 等后台扫描完成（首次 list_media 会触发扫描）
for i in $(seq 1 60); do
  r=$(q list_media '{"page":0,"page_size":1}')
  scanning=$(printf '%s' "$r" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result",{}).get("scanning"))')
  [ "$scanning" = "False" ] && break
  sleep 0.5
done
echo "find?  images=$(find media/images -type f | wc -l) videos=$(find media/videos -type f | wc -l) all=$(find media -type f | wc -l)"
python3 - <<'PY'
import json, subprocess, os
def q(method, params):
    out = subprocess.run(["python3", os.path.expanduser("~/t42/t42-ipc.py"), os.path.expanduser("~/t42/ctl.sock"), method, json.dumps(params)],
                         capture_output=True, text=True, timeout=30).stdout
    return json.loads(out)
for label, params in [
    ("默认(不传 filter)", {"page":0,"page_size":5}),
    ('filter="all"',      {"page":0,"page_size":5,"filter":"all"}),
    ('filter=""',         {"page":0,"page_size":5,"filter":""}),
    ('filter="image"',    {"page":0,"page_size":5,"filter":"image"}),
    ('filter="video"',    {"page":0,"page_size":5,"filter":"video"}),
    ('filter="bogus"',    {"page":0,"page_size":5,"filter":"bogus"}),
]:
    r = q("list_media", params)
    if r.get("ok"):
        res = r["result"]
        print(f"{label:22} ok=true  total={res['total']:3}  page={res['page']} items={len(res['items'])}  scanning={res['scanning']}")
    else:
        e = r.get("error") or {}
        print(f"{label:22} ok=false code={e.get('code')} detail={e.get('detail_code')} msg={e.get('message','')[:60]}")
PY
kill "$PID" 2>/dev/null
sleep 1
echo "残留进程：$(pgrep -f 't42/liuguang' | wc -l)"
