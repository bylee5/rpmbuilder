#!/usr/bin/env python3
# =============================================================================
# auto/status-render.py : 현황 페이지(HTML 한 장) 만들기
#
# 사용법: python3 -I auto/status-render.py <데이터 폴더> <출력 HTML>
#   데이터 폴더는 auto/status-page.sh 가 만든다 (로컬에서는 가짜 데이터로 화면 확인 가능):
#     meta.env          KEY=값 (GENERATED=epoch, MODE, TARGET_OS, ARCH, BASE_URL, CHECK_DATE, HOLD_ALL=0|1)
#     repos.tsv         <저장소 ID> <패키지 이름> <자동 대상 1|0>
#     check.tsv         auto/check-updates.sh 출력 (상태 저장소 PKG S3버전 S3Release 새값 사유)
#     rpms-<저장소>.tsv  S3 의 RPM: <올린 시각 YYYY-MM-DD HH:MM:SS> <크기> <파일 이름>
#     holds.txt         보류 중인 저장소 ID (한 줄에 하나)
#     windows.tsv       <저장소 ID> <LATEST 버전> <올린 시각>
#     history.tsv       <시각 epoch> <저장소> <버전> <Release> <ok|fail> <검사 결과> <분>
# 외부 파일(CSS·JS·글꼴)을 쓰지 않는다: 사내망·VPC 엔드포인트로만 열어도 그대로 보이도록.
# =============================================================================
import html
import os
import re
import sys
from collections import Counter
from datetime import datetime, timedelta, timezone

try:
    from zoneinfo import ZoneInfo
    KST = ZoneInfo("Asia/Seoul")
except Exception:  # tzdata 가 없는 환경
    KST = timezone(timedelta(hours=9))

data_dir, out_path = sys.argv[1], sys.argv[2]


def read_lines(name):
    p = os.path.join(data_dir, name)
    if not os.path.exists(p):
        return []
    with open(p, encoding="utf-8") as f:
        return [l.rstrip("\n") for l in f if l.strip() and not l.startswith("#")]


def tsv(name):
    return [l.split("\t") for l in read_lines(name)]


meta = {}
for l in read_lines("meta.env"):
    k, _, v = l.partition("=")
    meta[k] = v.strip().strip('"')

e = html.escape


def vkey(v):
    return tuple(int(x) for x in re.findall(r"\d+", v))


def kst(ts):
    return datetime.fromtimestamp(ts, KST)


def s3_time(s):
    # aws s3 ls 는 실행한 서버의 지역 시각으로 출력: status-page.sh 가 UTC 로 실행 (TZ=UTC)
    return datetime.strptime(s, "%Y-%m-%d %H:%M:%S").replace(tzinfo=timezone.utc).astimezone(KST)


def size(n):
    n = float(n)
    for u in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or u == "TB":
            return f"{n:.0f}{u}" if u in ("B", "KB") else f"{n:.1f}{u}"
        n /= 1024


now = kst(int(meta.get("GENERATED", "0")) or datetime.now().timestamp())
mode = meta.get("MODE", "?")
hold_all = meta.get("HOLD_ALL") == "1"
holds = set(read_lines("holds.txt"))

repos = {}  # repo -> dict
for row in tsv("repos.tsv"):
    repo, pkg, target = (row + ["", "", "0"])[:3]
    repos[repo] = {"pkg": pkg, "target": target == "1"}

check = {}
for row in tsv("check.tsv"):
    row += [""] * (7 - len(row))
    check[row[1]] = row

# S3 의 RPM: 패키지별 최신 버전, 보관 버전 수, 용량
for repo, r in repos.items():
    rows = tsv(f"rpms-{repo}.tsv")
    pat = re.compile(r"^" + re.escape(r["pkg"]) + r"-(\d[\d.]*)-(\d+)\..*\.rpm$")
    vers = {}
    total = 0
    for t, sz, name in [(x + ["", "", ""])[:3] for x in rows]:
        m = pat.match(name)
        if not m:
            continue
        total += int(sz or 0)
        key = (m.group(1), int(m.group(2)))
        up = s3_time(t)
        vers[key] = max(vers.get(key, up), up)
    r["versions"] = len({v for v, _ in vers})
    r["size"] = total
    if vers:
        latest = max(vers, key=lambda k: (vkey(k[0]), k[1]))
        r["s3"] = f"{latest[0]}-{latest[1]}"
        r["s3_ver"] = latest[0]
        r["uploaded"] = vers[latest]
    else:
        r["s3"] = r["s3_ver"] = ""
        r["uploaded"] = None

history = []
for row in tsv("history.tsv"):
    row += [""] * (7 - len(row))
    try:
        history.append((kst(int(row[0])), *row[1:7]))
    except ValueError:
        pass
history.sort(key=lambda x: x[0], reverse=True)
today_fail = {h[1] for h in history if h[0].date() == now.date() and h[4] == "fail"}

# dba-release 의 기본 켜짐/꺼짐 규칙과 같게: 같은 패키지 이름을 주는 저장소가 여럿이면 꺼짐
name_count = Counter(r["pkg"] for k, r in repos.items() if k != "dba-release")


# ---------- 저장소별 상태 ----------
# (등급, 표시, 비고): 등급은 정렬·색 (0 오류 → 5 최신)
def status_of(repo, r):
    c = check.get(repo)
    vendor = ""
    if c:
        st, _, _, cv, cr, nv, why = c[:7]
        vendor = {"same": cv, "rebuild": cv, "update": nv, "wait": nv, "empty": nv}.get(st, "")
    if repo in holds:
        return 2, "hold", "보류", f"hold-{repo} 파일", vendor
    if not r["target"]:
        return 4, "manual", "수동", "자동 배포 대상 아님 (targets.conf)", vendor
    if not c:
        return 1, "unknown", "확인 안 됨", "오늘 확인 결과에 없음", vendor
    if st == "error":
        return 0, "error", "오류", nv, vendor
    if st == "empty":
        return 0, "error", "S3 없음", "publish-s3.sh bootstrap 필요", vendor
    if repo in today_fail:
        return 0, "error", "배포 실패", "오늘 배포 검사 실패: S3 는 이전 버전 그대로", vendor
    if st == "wait":
        return 3, "wait", "대기", f"{why} 이후 배포 (배포 간격)", vendor
    if vendor and r["s3_ver"] and vkey(r["s3_ver"]) >= vkey(vendor):
        if st == "rebuild" and mode != "publish":
            return 3, "new", "재빌드 예정", why, vendor
        return 5, "ok", "최신", "", vendor
    if st in ("update", "rebuild"):
        return 3, "new", "새 버전" if st == "update" else "재빌드 예정", (
            "MODE=notify: 배포하지 않음" if mode != "publish" else why if st == "rebuild" else ""), vendor
    return 5, "ok", "최신", "", vendor


rows = []
for repo, r in repos.items():
    rank, cls, label, note, vendor = status_of(repo, r)
    rows.append((rank, repo, r, cls, label, note, vendor))
rows.sort(key=lambda x: (x[0], x[1]))
counts = Counter(x[3] for x in rows)

windows = sorted(tsv("windows.tsv"))


# ---------- HTML ----------
def badge(cls, label):
    return f'<span class="b b-{cls}">{e(label)}</span>'


base = meta.get("BASE_URL", "").rstrip("/")
out = []
w = out.append
w(f"""<!DOCTYPE html>
<html lang="ko"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>DBA 패키지 저장소 현황</title>
<style>
:root {{ --bg:#f6f7f9; --card:#fff; --fg:#1d2330; --muted:#667085; --line:#e4e7ec;
  --ok:#067647; --ok-bg:#dcfae6; --new:#175cd3; --new-bg:#d1e9ff; --wait:#b54708; --wait-bg:#fef0c7;
  --err:#b42318; --err-bg:#fee4e2; --hold:#475467; --hold-bg:#eaecf0; --code:#f2f4f7; }}
@media (prefers-color-scheme: dark) {{ :root {{ --bg:#0f1218; --card:#171b23; --fg:#e6e9ef; --muted:#98a2b3; --line:#2a303b;
  --ok:#75e0a7; --ok-bg:#053321; --new:#84caff; --new-bg:#102a56; --wait:#fdb022; --wait-bg:#4e1d09;
  --err:#fda29b; --err-bg:#55160c; --hold:#cfd4dc; --hold-bg:#2a303b; --code:#232834; }} }}
* {{ box-sizing:border-box }}
body {{ margin:0; background:var(--bg); color:var(--fg); font:14px/1.5 -apple-system,"Segoe UI","Malgun Gothic","Apple SD Gothic Neo",sans-serif }}
main {{ max-width:1200px; margin:0 auto; padding:24px 20px 48px }}
h1 {{ font-size:22px; margin:0 0 4px }} h2 {{ font-size:16px; margin:28px 0 10px }}
.sub {{ color:var(--muted); font-size:13px }}
.cards {{ display:grid; grid-template-columns:repeat(auto-fit,minmax(130px,1fr)); gap:10px; margin:18px 0 6px }}
.card {{ background:var(--card); border:1px solid var(--line); border-radius:10px; padding:12px 14px }}
.card .n {{ font-size:24px; font-weight:650; font-variant-numeric:tabular-nums }} .card .l {{ color:var(--muted); font-size:12px }}
.banner {{ background:var(--wait-bg); color:var(--wait); border-radius:10px; padding:10px 14px; margin-top:14px; font-weight:600 }}
.tbl {{ background:var(--card); border:1px solid var(--line); border-radius:10px; overflow-x:auto }}
table {{ border-collapse:collapse; width:100% }}
th, td {{ text-align:left; padding:8px 12px; border-bottom:1px solid var(--line); white-space:nowrap; vertical-align:top }}
td.wrap {{ white-space:normal; min-width:200px; color:var(--muted) }}
th {{ font-size:12px; color:var(--muted); font-weight:600; background:var(--card); position:sticky; top:0 }}
tr:last-child td {{ border-bottom:0 }}
.num {{ font-variant-numeric:tabular-nums }}
.b {{ display:inline-block; padding:1px 8px; border-radius:999px; font-size:12px; font-weight:600 }}
.b-ok {{ color:var(--ok); background:var(--ok-bg) }} .b-new {{ color:var(--new); background:var(--new-bg) }}
.b-wait {{ color:var(--wait); background:var(--wait-bg) }} .b-error {{ color:var(--err); background:var(--err-bg) }}
.b-hold, .b-manual, .b-unknown {{ color:var(--hold); background:var(--hold-bg) }}
code, pre {{ font-family:ui-monospace,SFMono-Regular,Consolas,monospace; font-size:12.5px }}
pre {{ background:var(--code); border-radius:8px; padding:10px 12px; overflow-x:auto; margin:6px 0 }}
.muted {{ color:var(--muted) }}
input[type=search] {{ width:260px; max-width:100%; padding:6px 10px; border:1px solid var(--line); border-radius:8px; background:var(--card); color:var(--fg); margin-bottom:8px }}
details {{ background:var(--card); border:1px solid var(--line); border-radius:10px; padding:10px 14px }}
summary {{ cursor:pointer; font-weight:600 }}
</style></head><body><main>
<h1>DBA 패키지 저장소 현황</h1>
<div class="sub">{e(now.strftime("%Y-%m-%d %H:%M"))} KST 갱신 · 대상 {e(meta.get("TARGET_OS", ""))}/{e(meta.get("ARCH", ""))} ·
MODE={e(mode)} ({"확인 후 자동 배포" if mode == "publish" else "확인·알림만"}) · 벤더 확인 {e(meta.get("CHECK_DATE", "-"))}</div>
""")
if hold_all:
    w('<div class="banner">전체 보류 중: 새 버전을 확인만 하고 배포하지 않습니다 (/etc/dba-repo/hold)</div>')

w('<div class="cards">')
for cls, label in (("ok", "최신"), ("new", "새 버전·재빌드 예정"), ("wait", "대기 (배포 간격)"),
                   ("error", "오류·실패"), ("hold", "보류"), ("manual", "수동 관리")):
    w(f'<div class="card"><div class="n">{counts.get(cls, 0)}</div><div class="l">{badge(cls, label)}</div></div>')
w("</div>")

w("<h2>저장소</h2>")
w('<input type="search" id="q" placeholder="저장소·패키지 검색" oninput="f()">')
w('<div class="tbl"><table id="t"><thead><tr><th>저장소 ID</th><th>패키지</th><th>상태</th><th>S3 최신</th>'
  '<th>올린 날짜</th><th>벤더 최신</th><th>보관</th><th>dba-release</th><th>비고</th></tr></thead><tbody>')
for rank, repo, r, cls, label, note, vendor in rows:
    up = r["uploaded"].strftime("%Y-%m-%d") if r["uploaded"] else "-"
    if repo == "dba-release":
        default = '<span class="muted">-</span>'
    elif name_count[r["pkg"]] > 1:
        default = f'<span title="dnf config-manager --set-enabled {e(repo)}">꺼짐 (메이저 선택)</span>'
    else:
        default = "켜짐"
    keep = f'{r["versions"]}개 · {size(r["size"])}' if r["versions"] else "-"
    w(f'<tr><td><code>{e(repo)}</code></td><td>{e(r["pkg"])}</td><td>{badge(cls, label)}</td>'
      f'<td class="num">{e(r["s3"] or "-")}</td><td class="num">{e(up)}</td><td class="num">{e(vendor or "-")}</td>'
      f'<td class="num">{keep}</td><td>{default}</td><td class="wrap">{e(note)}</td></tr>')
w("</tbody></table></div>")

if windows:
    w("<h2>Windows 배포물</h2>")
    w('<div class="tbl"><table><thead><tr><th>저장소 ID</th><th>최신 (LATEST)</th><th>올린 날짜</th><th>주소</th></tr></thead><tbody>')
    for row in windows:
        repo, latest, t = (row + ["", "", ""])[:3]
        up = s3_time(t).strftime("%Y-%m-%d") if t else "-"
        w(f'<tr><td><code>{e(repo)}</code></td><td class="num">{e(latest or "-")}</td><td class="num">{e(up)}</td>'
          f'<td><code>{e(base)}/windows/{e(repo)}/</code></td></tr>')
    w("</tbody></table></div>")

w("<h2>최근 배포 기록</h2>")
if history:
    w('<div class="tbl"><table><thead><tr><th>시각 (KST)</th><th>저장소</th><th>버전</th><th>결과</th><th>검사</th><th>소요</th></tr></thead><tbody>')
    for t, repo, ver, rel, res, tests, mins in history[:40]:
        b = badge("ok", "배포 완료") if res == "ok" else badge("error", "실패 (S3 그대로)")
        w(f'<tr><td class="num">{e(t.strftime("%Y-%m-%d %H:%M"))}</td><td><code>{e(repo)}</code></td>'
          f'<td class="num">{e(ver)}-{e(rel)}</td><td>{b}</td><td class="num">{e(tests or "-")}</td>'
          f'<td class="num">{e(mins + "분" if mins else "-")}</td></tr>')
    w("</tbody></table></div>")
else:
    w('<p class="muted">아직 자동 배포 기록이 없습니다.</p>')

w(f"""<h2>서버에서 설치</h2>
<details open><summary>Linux (dnf)</summary>
<pre>dnf install -y {e(base)}/repos/dba-release.rpm     # 모든 저장소 + 서명 공개키 등록
dnf install node-exporter                          # 도구·익스포터는 켜져 있음
dnf config-manager --set-enabled mysql84           # 같은 패키지를 주는 저장소(mysql·mongodb)는 메이저 하나만 켬
dnf install mysql
dnf update dba-release                             # 새 저장소가 생기면</pre>
<p class="muted">저장소 하나만: <code>curl -o /etc/yum.repos.d/&lt;저장소 ID&gt;.repo {e(base)}/repos/&lt;저장소 ID&gt;.repo</code></p>
</details>
<p></p>
<details><summary>Windows</summary>
<pre>iwr {e(base)}/windows/&lt;저장소 ID&gt;/&lt;설치 스크립트&gt; -OutFile x.ps1
.\\x.ps1 -RepoUrl {e(base)}/windows/&lt;저장소 ID&gt;</pre>
</details>
<p class="sub" style="margin-top:28px">이 페이지는 읽기 전용입니다. 배포·보류는 빌드 서버에서 합니다 (auto/README.md).
매일 자동 확인이 끝날 때 다시 만듭니다.</p>
<script>
function f() {{ var q = document.getElementById('q').value.toLowerCase();
  document.querySelectorAll('#t tbody tr').forEach(function (r) {{
    r.style.display = r.textContent.toLowerCase().indexOf(q) < 0 ? 'none' : ''; }}); }}
</script>
</main></body></html>
""")

with open(out_path, "w", encoding="utf-8") as fh:
    fh.write("\n".join(out))
print(out_path)
