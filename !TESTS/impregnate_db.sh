#!/usr/bin/env bash
# ojhub: остальные write-эндпоинты - проекты (add/edit), права (permAdd/perm/getOwners/getJoinLog),
# вики/гайды/теги/шаблоны/привязки, форумы, вакансии и отклики, работы (портфолио), профиль,
# push, подписки на проекты, alarms, bump, админ-эндпоинты.
# ТОЛЬКО свой dev-инстанс: ПИШЕТ в БД. Нужны ДВА активированных юзера без доступа друг к другу.
#
#   OJHUB_UT/DT    юзер 1 (владелец создаваемых проектов и вики)
#   OJHUB_UT2/DT2  юзер 2 (посторонний, потом совладелец; priority должен быть 0)
#   BASE, R, CLEAN=1 (удалять то, что умеет API), FULL=1 (лимиты: 30 работ, 20 push-подписок)
#
# Удалить проекты, вики, гайды, форумы и push через API нельзя: в конце скрипт печатает SQL для очистки.
# Сравнение двух БД: R=1 ./write_endpoints.sh | grep -E '^(PASS|FAIL|RES)' > a.txt  и diff.

for _l in "${LC_ALL:-}" en_US.UTF-8 C.UTF-8 ru_RU.UTF-8 en_US.utf8 C.utf8 ru_RU.utf8; do
  [[ -n "$_l" ]] || continue
  if [[ "$(LC_ALL=$_l bash -c 'x=привет; printf %s "${x^^}"' 2>/dev/null)" == "ПРИВЕТ" ]]; then export LC_ALL="$_l"; break; fi
done
BASE="${BASE:-http://127.0.0.1:80}"
API="$BASE/server/133"
UA="ojhub-write-test/1.0"
R="${R:-$RANDOM$RANDOM}"
UT="${OJHUB_UT:-}"; DT="${OJHUB_DT:-}"; UT2="${OJHUB_UT2:-}"; DT2="${OJHUB_DT2:-}"
CLEAN="${CLEAN:-1}"; FULL="${FULL:-0}"
TAB=$'\t'
T="$(mktemp -d)"; : > "$T/leaks"; : > "$T/errtxt"
pass=0; fail=0
H=()
MADE_WORKS=(); MADE_VACS=(); MADE_OWN=(); MADE_SUBS=()

LEAK_RE='goroutine|panic|runtime error|\.go:[0-9]+|/home/|/usr/|nil pointer|database is locked|SQLITE|SQL logic error|no such (table|column|function)|constraint failed|near "[^"]*": syntax error|mysql|SQL syntax|Error 1[0-9]{3}'
ERRTXT_RE='sql:|strconv\.|failed to get|find error|Error with user'
JSONRE='^(\{|\[|null)'

as_guest() { H=(); }
as_user1() { H=(-H "User-Token: $UT"  -H "Device-Static: $DT"); }
as_user2() { H=(-H "User-Token: $UT2" -H "Device-Static: $DT2"); }

body() {
  local out; out=$(curl -sS -m 40 -A "$UA" "$@" 2>&1)
  if [[ "$out" =~ $LEAK_RE ]]; then echo "!!! LEAK: ${out:0:200}" >&2; echo x >> "$T/leaks"
  elif [[ "$out" =~ $ERRTXT_RE ]]; then echo "~~~ ERRTXT: ${out:0:120}" >&2; echo x >> "$T/errtxt"; fi
  printf '%s' "$out"
}
GET()  { local p="$1"; shift; local a=() x; for x in "$@"; do a+=(--data-urlencode "$x"); done
         body -G "${H[@]}" "$API/$p.php" "${a[@]}"; }
POST() { local p="$1"; shift; local a=() x; for x in "$@"; do a+=(--data-urlencode "$x"); done
         body -X POST "${H[@]}" "$API/$p.php" "${a[@]}"; }
# multipart: MP путь "query-string или пусто" поле=значение ... (значения как есть, без разбора @ и <)
MP()   { local p="$1" q="$2"; shift 2; local a=() x; for x in "$@"; do a+=(--form-string "$x"); done
         body -X POST "${H[@]}" "$API/$p.php${q:+?$q}" "${a[@]}"; }

cls() {
  local s="$1"
  if [[ -z "$s" ]]; then echo "(пусто)"
  elif [[ "$s" =~ $JSONRE ]]; then echo json
  elif [[ "$s" =~ ^-?[0-9]+$ ]]; then echo "num:$s"
  else echo "${s:0:50}"; fi
}
res()   { echo "RES  $1 => $2"; }
probe() { res "$1" "$(cls "$2")"; }
expect() { if [[ "$3" =~ $2 ]]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1  => [${3:0:160}]"; fail=$((fail+1)); fi; }
expect_eq() { if [[ "$2" == "$3" ]]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1  => [${2:0:80}] != [${3:0:80}]"; fail=$((fail+1)); fi; }
section() { echo; echo "=== $* ==="; }
info() { echo "[ИНФО] $*"; }
ids()  { grep -oE '"[a-z][0-9]+": ?\{' | tr -dc '0-9\n'; }
jid()  { grep -oE "\"$1\": ?[0-9]+" | head -1 | cut -d: -f2 | tr -d ' '; }
rep()  { local i out=""; for ((i=0;i<$2;i++)); do out+="$1"; done; printf '%s' "$out"; }
findp() { GET search/new "channel=$2" method=0 "name=$1" | ids | head -1; }   # id проекта по метке в названии
find_owned() {
  local title="$1" prefix="$2"
  GET loginT | python3 -c '
import json, sys
data = json.load(sys.stdin)
projects = data[1][0]
title, prefix = sys.argv[1], sys.argv[2]
for key, project in projects.items():
    if key.startswith(prefix) and project.get("title") == title:
        print(key[1:])
        break
' "$title" "$prefix"
}
camp_access() { local o; o=$(GET send/campEdit "id=$1"); [[ "$o" == \[* ]] && echo yes || echo no; }
owners_has() { GET content/getOwners "id=$1" "type=$2" | grep -oE ",$3\]" | wc -l | tr -d ' '; }   # сколько раз uid в списке
mkproj() { # endpoint title [доп. поля] : проект с multi-lang описанием
  local ep="$1" t="$2"; shift 2
  MP "send/$ep" "" "title=$t" "description=RU${TAB}Описание $t $R <b>x</b>" "short=RU${TAB}Коротко $R" \
     "tags[]=1" "tags[]=2" "os[]=3" "links[]=site" "links[]=https://example.com/$R" "$@"
}

cleanup() {
  if [[ "$CLEAN" == 1 ]]; then
    local w v o
    as_user2; for w in "${MADE_WORKS[@]}"; do curl -s -o /dev/null -m 10 -X POST "${H[@]}" --data-urlencode "id=$w" "$API/user/workDelete.php"; done
    for o in "${MADE_SUBS[@]}"; do curl -s -o /dev/null -m 10 "${H[@]}" "$API/gdps/unsub.php?id=$o"; done
    as_user1; for v in "${MADE_VACS[@]}"; do curl -s -o /dev/null -m 10 "${H[@]}" "$API/vacans/removeVac.php?id=$v"; done
    for o in "${MADE_OWN[@]}"; do # "id|type|user"
      IFS='|' read -r a b c <<< "$o"
      curl -s -o /dev/null -m 10 "${H[@]}" "$API/send/perm.php?id=$a&type=$b&user=$c"
    done
  fi
  rm -rf "$T"
}
trap cleanup EXIT

# ---------- PREFLIGHT ----------
section "PREFLIGHT"
if [[ -z "$UT" || -z "$DT" || -z "$UT2" || -z "$DT2" ]]; then
  echo "нужны OJHUB_UT, OJHUB_DT, OJHUB_UT2, OJHUB_DT2 (два активированных юзера)"; exit 1
fi
as_user1; out=$(GET likesT); [[ "$out" =~ ^\{ ]] || { echo "юзер 1: токены не подошли ([${out:0:60}])"; exit 1; }
as_user2; out=$(GET likesT); [[ "$out" =~ ^\{ ]] || { echo "юзер 2: токены не подошли ([${out:0:60}])"; exit 1; }
as_user1; WJ1=$(MP send/newWiki "" "title=ZZT$R-wiki1" "text=Тест $R" "language=RU")
as_user2; WJ2=$(MP send/newWiki "" "title=ZZT$R-wiki2" "text=Тест $R" "language=RU")
W1=$(echo "$WJ1" | jid ID); U1=$(echo "$WJ1" | jid userId)
W2=$(echo "$WJ2" | jid ID); U2=$(echo "$WJ2" | jid userId)
echo "юзер1: userId=${U1:-?} wiki=${W1:-?}   юзер2: userId=${U2:-?} wiki=${W2:-?}"
if [[ -z "$U1" || -z "$U2" || -z "$W1" || -z "$W2" ]]; then echo "не удалось создать вики (ответ: [${WJ1:0:80}] / [${WJ2:0:80}])"; exit 1; fi
[[ "$U1" == "$U2" ]] && { echo "токены принадлежат одному юзеру"; exit 1; }
as_guest
ROLE1=$(GET content/getUser "id=$U1" | jid role); ROLE2=$(GET content/getUser "id=$U2" | jid role)
echo "role: юзер1=${ROLE1:-?} юзер2=${ROLE2:-?}"
[[ "${ROLE2:-0}" != 0 ]] && echo "ВНИМАНИЕ: у юзера 2 priority>0 (админ): проверки прав недействительны"

# ---------- 1. ГОСТЬ ----------
section "ГОСТЬ: write-эндпоинты (Access denied)"
GUEST_EPS="send/campAdd send/showAdd send/pereAdd send/teleAdd send/permAdd send/perm send/bump gdps/sub gdps/unsub gdps/subs sub
send/newWiki send/editWiki wiki/colors wiki/setMainWiki send/newGuide forum/create forum/createPost send/forumPost
send/vacsAdd send/vacsEdit vacans/get vacans/apply vacans/removeApl vacans/edit vacans/applies vacans/removeVac
user/workAdd user/workEdit user/workDelete user/workVerify user/setNickname user/setSocials user/setResume
send/writeAlarm send/deleteAlarm content/getAlarms content/getAlarm user/removeDevice user/devices
search/conntectWiki search/conntectContent content/getJoinLog wiki/templateSave wiki/templateDelete
wiki/templateGet wiki/templatesGet content/getGuidesAdmin"
as_guest
for ep in $GUEST_EPS; do expect "guest $ep" '^Access denied' "$(POST "$ep")"; done
as_user2
expect "юзер2 (не админ): Aaction"     '^Access denied' "$(GET Aaction type=0 id=1 action=check)"
expect "юзер2 (не админ): !newTakeAll" '^Access denied' "$(GET '!newTakeAll')"
as_guest
info "send/reportGdps не тестируется: без авторизации шлёт сообщение в Telegram-вебхук"

# ---------- 2. ПРОЕКТЫ: add ----------
section "ПРОЕКТЫ: campAdd/showAdd/pereAdd/teleAdd"
as_user1
expect "campAdd: не multipart -> code -1" '"code":"-1"' "$(POST send/campAdd title=x)"
expect "campAdd: без title -> -27" '^-27$' "$(MP send/campAdd "" language=RU description=x)"
expect "campAdd: без description -> -27" '^-27$' "$(MP send/campAdd "" "title=ZZT$R-nodesc")"
expect "campAdd: description без табуляции -> -28" '"code":"-28"' "$(MP send/campAdd "" "title=ZZT$R-x" "description=без табуляции")"
expect "campAdd: неизвестный язык -> -28" '"code":"-28"' "$(MP send/campAdd "" "title=ZZT$R-x" "description=XX${TAB}текст")"
expect "campAdd: дубль языка -> -28" '"code":"-28"' "$(MP send/campAdd "" "title=ZZT$R-x" "description=RU${TAB}a" "description=RU${TAB}b")"
expect "campAdd: description 5001 -> -28" '"code":"-28"' "$(MP send/campAdd "" "title=ZZT$R-x" "description=RU${TAB}$(rep a 5001)")"
expect "campAdd: short 201 -> -29" '"code":"-29"' "$(MP send/campAdd "" "title=ZZT$R-x" "description=RU${TAB}ok" "short=RU${TAB}$(rep a 201)")"
for n in "ZZT$R-nodesc" "ZZT$R-x"; do
  expect "после отказов проект '$n' не создан" '^$' "$(findp "$n" 0)"
done

mkproj campAdd "ZZT$R-c0" >/dev/null;  C0=$(find_owned "ZZT$R-c0" c)
mkproj showAdd "ZZT$R-c1" >/dev/null;  C1=$(find_owned "ZZT$R-c1" s)
mkproj pereAdd "ZZT$R-c2" >/dev/null;  C2=$(find_owned "ZZT$R-c2" p)
mkproj teleAdd "ZZT$R-c3" >/dev/null;  C3=$(find_owned "ZZT$R-c3" t)
expect "campAdd -> проект найден поиском в канале 0" '^[0-9]+$' "$C0"
expect "showAdd -> канал 1" '^[0-9]+$' "$C1"
expect "pereAdd -> канал 2" '^[0-9]+$' "$C2"
expect "teleAdd -> канал 3" '^[0-9]+$' "$C3"
if [[ -z "$C0" ]]; then echo "проект не создался - дальше нечего проверять"; exit 1; fi
as_user2; mkproj campAdd "ZZT$R-p2" >/dev/null; P2=$(findp "ZZT$R-p2" 0)
expect "campAdd юзером2 -> проект P2" '^[0-9]+$' "$P2"
as_guest
out=$(GET content/camp "id=$C0")
expect "content/camp: название и описание (кириллица, эмодзи)" '^ok$' "$([[ "$out" == *"ZZT$R-c0"* && "$out" == *'Описание'* && "$out" == *'🔥'* ]] && echo ok || echo bad)"
expect "content/camp: <b> экранирован" '^ok$' "$([[ "$out" != *'<b>'* ]] && echo ok || echo bad)"
echo "x" > "$T/notimg.txt"
as_user1
out=$(body -X POST "${H[@]}" "$API/send/campAdd.php" --form-string "title=ZZT$R-badimg" --form-string "description=RU${TAB}ok" -F "img=@$T/notimg.txt;type=image/png")
expect "campAdd: не-картинка -> -3" '"code":"-3"' "$out"
expect "campAdd: после -3 проект НЕ остаётся в базе (сейчас INSERT идёт до CheckImage)" '^$' "$(findp "ZZT$R-badimg" 0)"
head -c 100000 /dev/zero | tr '\0' 'T' > "$T/bigtitle"
r=$(body -X POST "${H[@]}" "$API/send/campAdd.php" -F "title=<$T/bigtitle" --form-string "description=RU${TAB}ok")
probe "campAdd: title 100KB (лимита нет?)" "$(echo "$r" | head -c 30)"

# ---------- 3. ПРОЕКТЫ: edit ----------
section "ПРОЕКТЫ: campEdit и друзья"
as_user1
out=$(GET send/campEdit "id=$C0")
expect "campEdit GET владельцем -> массив с названием" '^\[.*ZZT'"$R"'-c0' "$out"
as_user2
expect "campEdit GET посторонним -> -2" '^-2$' "$(GET send/campEdit "id=$C0")"
expect "campEdit POST посторонним -> -2" '^-2$' "$(MP send/campEdit "id=$C0" "title=hack$R" "description=RU${TAB}hack")"
as_guest
expect "campEdit гостем -> Access denied" '^Access denied' "$(GET send/campEdit "id=$C0")"
expect "campEdit: несуществующий проект -> -6" '"code":"-6"' "$(GET send/campEdit id=2147483000)"
expect "campEdit: id=abc -> -7" '"code":"-7"' "$(GET send/campEdit id=abc)"
as_user1
expect "после атаки посторонним название прежнее" '^ok$' "$([[ "$(GET content/camp "id=$C0")" == *"ZZT$R-c0"* ]] && echo ok || echo bad)"
out=$(MP send/campEdit "id=$C0" "title=ZZT$R-c0-edited" "description=RU${TAB}Новое описание $R" "short=RU${TAB}Новое коротко")
expect "campEdit владельцем -> JSON" "$JSONRE" "$out"
out=$(GET content/camp "id=$C0")
expect "campEdit: название изменилось" '^ok$' "$([[ "$out" == *"ZZT$R-c0-edited"* && "$out" == *'Новое описание'* ]] && echo ok || echo bad)"
expect "campEdit: description 5001 -> -28" '"code":"-28"' "$(MP send/campEdit "id=$C0" "title=x" "description=RU${TAB}$(rep a 5001)")"
r=$(body -X POST "${H[@]}" "$API/send/campEdit.php?id=$C0" --form-string "title=ZZT$R-c0-edited" --form-string "description=RU${TAB}x" -F "img=@$T/notimg.txt;type=image/png")
expect "campEdit: не-картинка -> -3" '"code":"-3"' "$r"
probe "campEdit: только title без description (возвращает форму, не правит)" "$(MP send/campEdit "id=$C0" "title=ZZT$R-onlytitle")"
expect "campEdit: только title не переименовал проект" '^ok$' "$([[ "$(GET content/camp "id=$C0")" != *"ZZT$R-onlytitle"* ]] && echo ok || echo bad)"
echo "--- канал проекта задаётся эндпоинтом, а не проектом ---"
MP send/campEdit "id=$C2" "title=ZZT$R-c2" "description=RU${TAB}через campEdit" >/dev/null
INCH0=$(findp "ZZT$R-c2" 0)
res "pereAdd-проект после campEdit: переехал в канал 0?" "$([[ -n "$INCH0" ]] && echo да || echo нет)"
info "если да: правка через эндпоинт другого канала молча меняет channel (и soowners.channel расходится с проектом)"
MP send/pereEdit "id=$C2" "title=ZZT$R-c2" "description=RU${TAB}вернули" >/dev/null
echo "--- bump ---"
out=$(GET send/bump "id=$C0")
expect "bump владельцем -> [point,future,canBump] или no" '^(\[|no$)' "$out"
probe "bump повторно (кулдаун 2ч)" "$(GET send/bump "id=$C0")"
as_user2
probe "bump ЧУЖОГО проекта посторонним (в коде нет проверки доступа)" "$(GET send/bump "id=$C3")"
info "bump принимает любого активированного юзера без CheckGdpsAccess: если это не задумано, добавить проверку"

# ---------- 4. ПРАВА (permAdd / perm / getOwners / getJoinLog) ----------
section "ПРАВА НА ПРОЕКТ (userId=$U2)"
as_user2
expect "посторонний: campEdit -> нет доступа" '^no$' "$(camp_access "$C0")"
expect "посторонний: newsPost -> -2" '^-2$' "$(body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string "gdps=$C0" --form-string title=t --form-string text=t)"
expect "посторонний: getJoinLog -> Access denied" '^Access denied' "$(GET content/getJoinLog "id=$C0")"
expect "посторонний: permAdd (себя) -> -2" '^-2$' "$(GET send/permAdd "id=$C0" type=0 "user=$U2")"
expect "посторонний: vacsAdd -> -2" '^-2$' "$(MP send/vacsAdd "" "id=$C0" "title=t" "text=t" "short=t")"
as_user1
expect "владелец: getJoinLog -> JSON, первый элемент с названием" '^\[\["ZZT'"$R"'-c0' "$(GET content/getJoinLog "id=$C0")"
expect "permAdd: id=abc -> -2"       '^-2$' "$(GET send/permAdd id=abc type=0 "user=$U2")"
expect "permAdd: type=abc -> -2"     '^-2$' "$(GET send/permAdd "id=$C0" type=abc "user=$U2")"
expect "permAdd: user=abc -> -2"     '^-2$' "$(GET send/permAdd "id=$C0" type=0 user=abc)"
expect "permAdd: нет такого юзера -> -2" '^-2$' "$(GET send/permAdd "id=$C0" type=0 user=2147483000)"
expect "permAdd: нет такого проекта -> -2" '^-2$' "$(GET send/permAdd id=2147483000 type=0 "user=$U2")"
out=$(GET send/permAdd "id=$C0" type=0 "user=$U2"); MADE_OWN+=("$C0|0|$U2")
expect "permAdd владельцем -> [имя,userId]" '^\["[^"]*",'"$U2"'\]$' "$out"
expect "getOwners type=0: юзер2 в списке" '^1$' "$(owners_has "$C0" 0 "$U2")"
as_user2
expect "совладелец: campEdit доступен" '^yes$' "$(camp_access "$C0")"
nid=$(body -X POST "${H[@]}" "$API/send/newsPost.php" --form-string "gdps=$C0" --form-string "title=ZZT$R-cowner" --form-string "text=от совладельца")
expect "совладелец: newsPost -> id" '^[0-9]+$' "$nid"
[[ "$nid" =~ ^[0-9]+$ ]] && expect "совладелец: delete/newsPost -> id" "^$nid\$" "$(GET delete/newsPost "ide=$nid")"
vid=$(MP send/vacsAdd "" "id=$C0" "title=ZZT$R-covac" "text=t" "short=t"); [[ "$vid" =~ ^[0-9]+$ ]] && MADE_VACS+=("$vid")
expect "совладелец: vacsAdd -> id" '^[0-9]+$' "$vid"
expect "совладелец: permAdd другого -> -2 (добавляет только автор)" '^-2$' "$(GET send/permAdd "id=$C0" type=0 "user=$U1")"
expect "совладелец: getJoinLog доступен" '^\[\[' "$(GET content/getJoinLog "id=$C0")"
as_user1
GET send/permAdd "id=$C0" type=0 "user=$U2" >/dev/null
expect "дубль permAdd: юзер2 в getOwners ровно один раз (нет UNIQUE на soowners)" '^1$' "$(owners_has "$C0" 0 "$U2")"
echo "--- снятие прав с ЧУЖИМ type: ответ [2], а доступ остаётся? ---"
out=$(GET send/perm "id=$C0" type=1 "user=$U2")
res "perm с type=1 (канал не совпал) отвечает" "$(cls "$out")"
as_user2; AFTER=$(camp_access "$C0"); as_user1
expect "perm с неверным type не должен выглядеть успехом, а доступ - сохраняться" '^no$' "$AFTER"
out=$(GET send/perm "id=$C0" type=0 "user=$U2")
expect "perm с type=0 -> [2]" '^\[2\]$' "$out"
as_user2
expect "после perm type=0 доступа нет" '^no$' "$(camp_access "$C0")"
as_user1
expect "getOwners type=0: юзера2 больше нет" '^0$' "$(owners_has "$C0" 0 "$U2")"
echo "--- совладелец с каналом, не равным каналу проекта (невидимый для getOwners) ---"
GET send/permAdd "id=$C0" type=3 "user=$U2" >/dev/null; MADE_OWN+=("$C0|3|$U2")
expect "getOwners type=0 показывает всех, у кого есть доступ (юзер2 добавлен с type=3)" '^1$' "$(owners_has "$C0" 0 "$U2")"
as_user2; HAS=$(camp_access "$C0"); as_user1
res "доступ у юзера2 при soowners.channel=3 на проекте канала 0" "$HAS"
GET send/perm "id=$C0" type=0 "user=$U2" >/dev/null
as_user2
expect "perm type=0 (как делает UI) снимает доступ, выданный с type=3" '^no$' "$(camp_access "$C0")"
as_user1
GET send/perm "id=$C0" type=3 "user=$U2" >/dev/null
as_user2
expect "после чистки доступа нет" '^no$' "$(camp_access "$C0")"
info "FAIL выше = CheckGdpsAccess игнорирует soowners.channel, а listing и DELETE фильтруют по нему: невидимые совладельцы"
as_user1
echo "--- права на вики (type=-1, wikisoowners без channel) ---"
as_user2
expect "посторонний: editWiki -> -2" '^-2$' "$(MP send/editWiki "" "wikiId=$W1" "title=hack" "text=x")"
expect "посторонний: colors -> -2" '^-2$' "$(GET wiki/colors "wiki=$W1" color=red)"
expect "посторонний: newGuide -> -2" '^-2$' "$(MP send/newGuide "" "wikiId=$W1" "title=hack")"
as_user1
out=$(GET send/permAdd "id=$W1" type=-1 "user=$U2"); MADE_OWN+=("$W1|-1|$U2")
expect "permAdd на вики -> [имя,userId]" '^\["[^"]*",'"$U2"'\]$' "$out"
expect "getOwners type=-1: юзер2 в списке" '^1$' "$(owners_has "$W1" -1 "$U2")"
GET send/permAdd "id=$W1" type=-1 "user=$U2" >/dev/null
expect "дубль permAdd вики: юзер2 один раз (нет UNIQUE на wikisoowners)" '^1$' "$(owners_has "$W1" -1 "$U2")"
as_user2
expect "совладелец вики: editWiki -> JSON" '^\{' "$(MP send/editWiki "" "wikiId=$W1" "title=ZZT$R-wiki1" "text=правка совладельца" "language=RU")"
expect "совладелец вики: colors -> true" '^true$' "$(GET wiki/colors "wiki=$W1" color=red)"
expect "совладелец вики: permAdd другого -> -2" '^-2$' "$(GET send/permAdd "id=$W1" type=-1 "user=$U1")"
as_user1
expect "perm type=-1 -> [2]" '^\[2\]$' "$(GET send/perm "id=$W1" type=-1 "user=$U2")"
as_user2
expect "после снятия: editWiki -> -2" '^-2$' "$(MP send/editWiki "" "wikiId=$W1" "title=hack" "text=x")"

# ---------- 5. ВИКИ, ГАЙДЫ, ТЕГИ ----------
section "ВИКИ / ГАЙДЫ / ТЕГИ"
as_user1
expect "newWiki: без title -> -2" '^-2$' "$(MP send/newWiki "" text=x)"
expect "editWiki владельцем -> JSON с новым названием" '"title":"ZZT'"$R"'-wiki1-edit' "$(MP send/editWiki "" "wikiId=$W1" "title=ZZT$R-wiki1-edit" "text=правка" "language=RU")"
expect "editWiki: wikiId=abc -> Access denied" '^Access denied' "$(MP send/editWiki "" wikiId=abc "title=x")"
probe "editWiki: без title (молча ничего)" "$(MP send/editWiki "" "wikiId=$W1")"
expect "colors владельцем -> true" '^true$' "$(GET wiki/colors "wiki=$W1" color=blue)"
expect "colors: wiki=abc -> -1" '^-1$' "$(GET wiki/colors wiki=abc color=blue)"
G1=$(MP send/newGuide "" "wikiId=$W1" "title=ZZT$R-g1" "language=RU" "aftertext=после" "subtitle[]=Раздел 1" "subtext[]=Текст 1 🔥" "subtitle[]=Раздел 2" "subtext[]=Текст 2")
G2=$(MP send/newGuide "" "wikiId=$W1" "title=ZZT$R-g2" "language=RU" "aftertext=после" "subtitle[]=A" "subtext[]=B")
G3=$(MP send/newGuide "" "wikiId=$W1" "title=ZZT$R-g3" "language=RU" "aftertext=после" "subtitle[]=A" "subtext[]=B")
expect "newGuide -> id" '^[0-9]+$' "$G1"
expect "newGuide #2 -> id" '^[0-9]+$' "$G2"
expect "newGuide #3 -> id" '^[0-9]+$' "$G3"
probe "newGuide: без title (молча ничего)" "$(MP send/newGuide "" "wikiId=$W1")"
expect "newGuide: wikiId=abc -> -2" '^-2$' "$(MP send/newGuide "" wikiId=abc "title=x")"
as_user2
expect "newGuide посторонним -> -2" '^-2$' "$(MP send/newGuide "" "wikiId=$W1" "title=hack")"
expect "getGuidesAdmin посторонним -> -2" '^-2$' "$(GET content/getGuidesAdmin "wiki=$W1")"
as_user1
expect "getGuidesAdmin владельцем: гайды в списке" '^ok$' "$([[ "$(GET content/getGuidesAdmin "wiki=$W1")" == *"ZZT$R-g1"* ]] && echo ok || echo bad)"
as_guest
out=$(GET wiki/getGuide "wiki=$W1" "id=$G1")
expect "getGuide: название, разделы, эмодзи" '^ok$' "$([[ "$out" == *"ZZT$R-g1"* && "$out" == *'Раздел 1'* && "$out" == *'🔥'* ]] && echo ok || echo bad)"
as_user1
expect "editGuide GET-режим (без title) -> JSON" "$JSONRE" "$(GET send/editGuide "id=$G1")"
expect "editGuide правка -> число затронутых строк" '^[0-9]+$' "$(MP send/editGuide "id=$G1" "title=ZZT$R-g1-edit" "language=RU" "aftertext=новое" "subtitle[]=Новый" "subtext[]=Новый текст")"
as_guest
expect "getGuide: правка применилась" '^ok$' "$([[ "$(GET wiki/getGuide "wiki=$W1" "id=$G1")" == *"ZZT$R-g1-edit"* ]] && echo ok || echo bad)"
as_user2
expect "editGuide посторонним -> -2" '^-2$' "$(MP send/editGuide "id=$G1" "title=hack")"
as_user1
expect "editGuide: id=abc -> -2" '^-2$' "$(MP send/editGuide id=abc "title=x")"
expect "editGuide: несуществующий -> -2" '^-2$' "$(MP send/editGuide "id=2147483000" "title=x")"
expect "setMainWiki владельцем -> id главного гайда" '^[0-9]+$' "$(GET wiki/setMainWiki "guide=$G1")"
expect "setMainWiki: guide=abc -> -1" '^-1$' "$(GET wiki/setMainWiki guide=abc)"
expect "setMainWiki: несуществующий -> -1" '^-1$' "$(GET wiki/setMainWiki guide=2147483000)"
as_user2
expect "setMainWiki посторонним -> -2" '^-2$' "$(GET wiki/setMainWiki "guide=$G1")"
as_user1
echo "--- теги гайдов (wikiTag) ---"
TAG="tag-zzt$R"
expect "setWikiTag -> пусто (успех)" '^$' "$(GET wiki/setWikiTag "id=$G1" "tag=$TAG" "wiki=$W1")"
as_guest
expect "getGuide по тегу -> находит гайд" '^ok$' "$([[ "$(GET wiki/getGuide "wiki=$W1" "id=$TAG")" == *"ZZT$R-g1"* ]] && echo ok || echo bad)"
expect "getGuide по тегу в ДРУГОМ регистре -> находит (в MariaDB wikiTag был регистронезависим)" '^ok$' "$([[ "$(GET wiki/getGuide "wiki=$W1" "id=${TAG^^}")" == *"ZZT$R-g1"* ]] && echo ok || echo bad)"
as_user1
expect "setWikiTag: дубль тега -> -3" '^-3$' "$(GET wiki/setWikiTag "id=$G2" "tag=$TAG" "wiki=$W1")"
expect "setWikiTag: тот же тег в другом регистре -> -3 (регистронезависимая уникальность)" '^-3$' "$(GET wiki/setWikiTag "id=$G2" "tag=${TAG^^}" "wiki=$W1")"
expect "setWikiTag: начинается с цифры -> -1" '^-1$' "$(GET wiki/setWikiTag "id=$G2" "tag=9tag$R" "wiki=$W1")"
expect "setWikiTag: недопустимые символы -> -2" '^-2$' "$(GET wiki/setWikiTag "id=$G2" "tag=bad tag!" "wiki=$W1")"
expect "setWikiTag: wiki=abc -> -2" '^-2$' "$(GET wiki/setWikiTag "id=$G2" "tag=ok$R" wiki=abc)"
expect "setWikiTag: уникальность проверяется по wiki гайда, а не по параметру (обход через wiki=$W2)" '^-3$' "$(GET wiki/setWikiTag "id=$G3" "tag=$TAG" "wiki=$W2")"
as_user2
expect "setWikiTag посторонним -> -2" '^-2$' "$(GET wiki/setWikiTag "id=$G1" "tag=hack$R" "wiki=$W1")"
as_user1
echo "--- шаблоны вики ---"
as_user2
expect "templateSave посторонним -> -1" '^-1$' "$(POST wiki/templateSave "id=$W1" "name=zzt$R" method=GET content=x)"
expect "templateGet посторонним" '^(-1|-2|Access denied|\[|\{|null)' "$(GET wiki/templateGet "id=$W1" "name=zzt$R")"
as_user1
probe "templateSave владельцем" "$(POST wiki/templateSave "id=$W1" "name=zzt$R" method=GET "content=Привет {{1}}")"
probe "templateGet владельцем" "$(GET wiki/templateGet "id=$W1" "name=zzt$R")"
probe "templateGet в другом регистре имени (MariaDB ci, SQLite binary)" "$(GET wiki/templateGet "id=$W1" "name=ZZT$R")"
probe "templatesGet" "$(GET wiki/templatesGet "id=$W1" page=0)"
probe "templateDelete владельцем" "$(GET wiki/templateDelete "id=$W1" "name=zzt$R")"
echo "--- форум ---"
as_user2
probe "forum/create посторонним (молча ничего)" "$(POST forum/create "id=$W1")"
as_user1
F1=$(POST forum/create "id=$W1")
expect "forum/create владельцем -> id форума (PostForm без ParseForm может не работать)" '^[0-9]+$' "$F1"
if [[ "$F1" =~ ^[0-9]+$ ]]; then
  out=$(POST forum/createPost "forumId=$F1" "title=ZZT$R <i>t</i>" "text=Пост $R 🔥 <b>x</b>")
  expect "createPost -> [forumId,postId]" '^\['"$F1"',[0-9]+\]$' "$out"
  PID=$(echo "$out" | grep -oE ',[0-9]+\]' | tr -dc '0-9')
  as_guest
  if [[ -n "$PID" ]]; then
    g=$(GET forum/getPost "id=$PID")
    expect "getPost: текст и эмодзи на месте, разметка экранирована" '^ok$' "$([[ "$g" == *'🔥'* && "$g" != *'<b>'* && "$g" != *'<i>'* ]] && echo ok || echo bad)"
  fi
  expect "getPosts: пост в списке" '^ok$' "$([[ "$(GET forum/getPosts "id=$F1")" == *"ZZT$R"* ]] && echo ok || echo bad)"
  as_user2
  probe "createPost юзером2 в чужой форум (проверки доступа нет?)" "$(POST send/forumPost "forumId=$F1" "title=ZZT$R-u2" "text=от юзера2")"
  as_user1
  expect "createPost без text -> -1" '^-1$' "$(POST forum/createPost "forumId=$F1" "title=t")"
  probe "createPost: forumId=abc" "$(POST forum/createPost forumId=abc title=t text=t)"
fi
echo "--- привязка вики <-> проект ---"
as_user2
expect "conntectWiki посторонним -> Access denied" '^Access denied' "$(POST search/conntectWiki "id=$W1" "connectTo=$C0")"
as_user1
probe "conntectWiki владельцем обоих (1-й вызов)" "$(POST search/conntectWiki "id=$W1" "connectTo=$C0")"
probe "conntectWiki (2-й вызов - отвязка?)" "$(POST search/conntectWiki "id=$W1" "connectTo=$C0")"
probe "conntectContent (1-й вызов)" "$(POST search/conntectContent "id=$C0" "connectTo=$W1")"
probe "conntectContent (2-й вызов)" "$(POST search/conntectContent "id=$C0" "connectTo=$W1")"

# ---------- 6. ВАКАНСИИ ----------
section "ВАКАНСИИ И ОТКЛИКИ"
as_user2
expect "vacsAdd посторонним -> -2" '^-2$' "$(MP send/vacsAdd "" "id=$C0" "title=t" "text=t" "short=t")"
as_user1
V1=$(MP send/vacsAdd "" "id=$C0" "title=ZZT$R-vac" "text=Текст вакансии 🔥" "short=коротко" "tags[]=1")
[[ "$V1" =~ ^[0-9]+$ ]] && MADE_VACS+=("$V1")
expect "vacsAdd владельцем -> id" '^[0-9]+$' "$V1"
expect "vacsAdd: id=abc -> -2" '^-2$' "$(MP send/vacsAdd "" id=abc "title=t")"
expect "vacsAdd: нет проекта -> -2" '^-2$' "$(MP send/vacsAdd "" id=2147483000 "title=t")"
if [[ "$V1" =~ ^[0-9]+$ ]]; then
  expect "vacans/get владельцем: вакансия в списке" '^ok$' "$([[ "$(GET vacans/get "id=$C0" page=0)" == *"ZZT$R-vac"* ]] && echo ok || echo bad)"
  expect "vacans/edit (форма) владельцем -> JSON" '^\{|^\[' "$(GET vacans/edit "id=$V1")"
  expect "vacans/edit: id=abc -> -2" '^-2$' "$(GET vacans/edit id=abc)"
  expect "vacsEdit -> 1" '^1$' "$(MP send/vacsEdit "" "id=$V1" "title=ZZT$R-vac2" "text=новый" "short=новое")"
  expect "vacsEdit: id=abc -> -5" '^-5$' "$(MP send/vacsEdit "" id=abc "title=x")"
  expect "vacsEdit: нет вакансии -> -4" '^-4$' "$(MP send/vacsEdit "" id=2147483000 "title=x")"
  as_guest
  expect "content/vacsC: правка применилась" '^ok$' "$([[ "$(GET content/vacsC "id=$V1")" == *"ZZT$R-vac2"* ]] && echo ok || echo bad)"
  as_user2
  expect "vacsEdit посторонним -> -2" '^-2$' "$(MP send/vacsEdit "" "id=$V1" "title=hack")"
  expect "vacans/edit посторонним -> -2" '^-2$' "$(GET vacans/edit "id=$V1")"
  expect "vacans/applies посторонним -> -2" '^-2$' "$(GET vacans/applies "vacid=$V1" page=0)"
  expect "vacans/removeVac посторонним -> -2" '^-2$' "$(GET vacans/removeVac "id=$V1")"
  A1=$(GET vacans/apply "id=$V1")
  expect "apply юзером2 -> id отклика" '^[0-9]+$' "$A1"
  expect "apply повторно -> -1" '^-1$' "$(GET vacans/apply "id=$V1")"
  probe "apply: id=abc" "$(GET vacans/apply id=abc)"
  probe "apply: несуществующая вакансия" "$(GET vacans/apply id=2147483000)"
  as_user1
  expect "vacans/applies владельцем: отклик виден" '^ok$' "$([[ "$(GET vacans/applies "vacid=$V1" page=0)" == *"$U2"* ]] && echo ok || echo bad)"
  A2=$(GET vacans/apply "id=$V1")
  expect "apply владельцем на свою вакансию -> id" '^[0-9]+$' "$A2"
  as_user2
  expect "removeApl чужого отклика посторонним -> Access denied" 'Access denied' "$(GET vacans/removeApl "id=$A2")"
  expect "removeApl своего -> 1" '^1$' "$(GET vacans/removeApl "id=$A1")"
  probe "removeApl уже удалённого" "$(GET vacans/removeApl "id=$A1")"
  A3=$(GET vacans/apply "id=$V1")
  as_user1
  expect "removeApl чужого отклика владельцем вакансии -> 1" '^1$' "$(GET vacans/removeApl "id=$A3")"
  expect "removeApl своего отклика -> 1" '^1$' "$(GET vacans/removeApl "id=$A2")"
  expect "removeVac владельцем -> 1" '^1$' "$(GET vacans/removeVac "id=$V1")"
  as_guest
  probe "content/vacsC после удаления" "$(GET content/vacsC "id=$V1")"
fi

# ---------- 7. РАБОТЫ (портфолио) ----------
section "РАБОТЫ (user/work*)"
as_user2
expect "workAdd GET -> Bad method" '^Bad method' "$(GET user/workAdd)"
expect "workAdd: нет linkType -> Bad linkType" '^Bad linkType' "$(MP user/workAdd "" "title=t" "text=t" "gdpsId=$C0")"
expect "workAdd: linkType=2 -> Bad linkType" '^Bad linkType' "$(MP user/workAdd "" "title=t" "text=t" "gdpsId=$C0" linkType=2)"
expect "workAdd: пустой title -> Bad title" '^Bad title' "$(MP user/workAdd "" "title= " "text=t" "gdpsId=$C0" linkType=0)"
expect "workAdd: title 101 символ -> Bad title" '^Bad title' "$(MP user/workAdd "" "title=$(rep ж 101)" "text=t" "gdpsId=$C0" linkType=0)"
expect "workAdd: text 2001 -> Bad text" '^Bad text' "$(MP user/workAdd "" "title=t" "text=$(rep ж 2001)" "gdpsId=$C0" linkType=0)"
expect "workAdd: пустая ссылка -> Bad link" '^Bad link' "$(MP user/workAdd "" "title=t" "text=t" "gdpsId=" linkType=0)"
expect "workAdd: проект abc -> Bad project id" '^Bad project id' "$(MP user/workAdd "" "title=t" "text=t" "gdpsId=abc" linkType=0)"
expect "workAdd: нет проекта -> Project not found" '^Project not found' "$(MP user/workAdd "" "title=t" "text=t" "gdpsId=2147483000" linkType=0)"
expect "workAdd: ftp:// -> Bad url" '^Bad url' "$(MP user/workAdd "" "title=t" "text=t" "gdpsId=ftp://x.y" linkType=1)"
out=$(MP user/workAdd "" "title=ZZT$R-work" "text=Работа $R 🔥" "gdpsId=$C0" linkType=0)
expect "workAdd (проект C0) -> JSON [id,название,канал,...]" '^\[[0-9]+,"' "$out"
WK1=$(echo "$out" | grep -oE '^\[[0-9]+' | tr -d '['); [[ -n "$WK1" ]] && MADE_WORKS+=("$WK1")
expect "workAdd: в ответе название проекта" '^ok$' "$([[ "$out" == *"ZZT$R-c0"* ]] && echo ok || echo bad)"
out=$(MP user/workAdd "" "title=ZZT$R-work-url" "text=Внешняя" "gdpsId=https://example.com/$R" linkType=1)
expect "workAdd (внешняя ссылка) -> JSON" '^\[[0-9]+,' "$out"
WK2=$(echo "$out" | grep -oE '^\[[0-9]+' | tr -d '['); [[ -n "$WK2" ]] && MADE_WORKS+=("$WK2")
as_guest
expect "user/works: оба в списке" '^ok$' "$([[ "$(GET user/works "id=$U2")" == *"ZZT$R-work"* && "$(GET user/works "id=$U2")" == *"ZZT$R-work-url"* ]] && echo ok || echo bad)"
as_user2
expect "workEdit GET-режим -> JSON с title" '"title":"ZZT'"$R"'-work"' "$(GET user/workEdit "id=$WK1")"
as_user1
expect "workEdit чужой работы -> -2" '^-2$' "$(MP user/workEdit "id=$WK1" "title=hack" "text=hack" "gdpsId=$C0" linkType=0)"
expect "workDelete чужой работы -> -1" '^-1$' "$(POST user/workDelete "id=$WK1")"
expect "workVerify: внешняя ссылка/чужая работа -> -2" '^-2$' "$(POST user/workVerify "id=$WK2")"
as_user2
expect "workEdit своей -> JSON с новым названием" '^\[[0-9]+,.*ZZT'"$R"'-work-edit' "$(MP user/workEdit "id=$WK1" "title=ZZT$R-work-edit" "text=правка" "gdpsId=$C0" linkType=0)"
expect "workEdit: title пустой + text -> форма (GET-режим)" '^\{' "$(MP user/workEdit "id=$WK1" "title=" "text=")"
expect "workEdit: 101 символ -> -27" '"code":"-27"' "$(MP user/workEdit "id=$WK1" "title=$(rep ж 101)" "text=x" "gdpsId=$C0" linkType=0)"
expect "workEdit: linkType=5 -> -28" '"code":"-28"' "$(MP user/workEdit "id=$WK1" "title=t" "text=x" "gdpsId=$C0" linkType=5)"
expect "workEdit: нет проекта -> -6" '"code":"-6"' "$(MP user/workEdit "id=$WK1" "title=t" "text=x" "gdpsId=2147483000" linkType=0)"
expect "workVerify СВОЕЙ работы на чужой проект -> -2" '^-2$' "$(POST user/workVerify "id=$WK1")"
as_user1
V=$(POST user/workVerify "id=$WK1")
expect "workVerify автором проекта -> 1 (UPDATE ... JOIN в works.go - синтаксис MySQL)" '^1$' "$V"
expect "workVerify повторно -> 0 (переключатель)" '^0$' "$(POST user/workVerify "id=$WK1")"
POST user/workVerify "id=$WK1" >/dev/null
echo "--- смена проекта в работе сбрасывает проверку (gdpsChecked = IF/CASE) ---"
if [[ -n "$P2" ]]; then
  as_user2
  MP user/workEdit "id=$WK1" "title=ZZT$R-work-edit" "text=правка" "gdpsId=$P2" linkType=0 >/dev/null
  V=$(POST user/workVerify "id=$WK1")
  expect "после смены проекта автор P2 (юзер2) подтверждает -> 1 (значит, проверка сбросилась)" '^1$' "$V"
fi
echo "--- лимит и удаление ---"
as_user2
if [[ "$FULL" == 1 ]]; then
  for i in $(seq 1 30); do
    o=$(MP user/workAdd "" "title=ZZT$R-lim$i" "text=x" "gdpsId=https://example.com/$i" linkType=1)
    w=$(echo "$o" | grep -oE '^\[[0-9]+' | tr -d '['); [[ -n "$w" ]] && MADE_WORKS+=("$w")
  done
  expect "лимит работ: сверх 30 -> Works limit reached" '^Works limit reached' "$(MP user/workAdd "" "title=x" "text=x" "gdpsId=https://example.com/x" linkType=1)"
else info "лимит 30 работ - только с FULL=1"; fi
expect "workDelete своей -> id" "^$WK2\$" "$(POST user/workDelete "id=$WK2")"
expect "workDelete повторно -> -1" '^-1$' "$(POST user/workDelete "id=$WK2")"
expect "workDelete: id=abc -> -7" '"code":"-7"' "$(POST user/workDelete id=abc)"

# ---------- 8. ПРОФИЛЬ (юзер2) ----------
section "ПРОФИЛЬ: nickname / resume / socials"
as_guest
PJ=$(GET content/getUser "id=$U2")
NICK0=$(echo "$PJ" | sed -nE 's/.*"username":"([^"]*)".*/\1/p')
RES0=$(echo "$PJ" | sed -nE 's/.*"resume":"([^"]*)".*/\1/p')
SOC0=$(echo "$PJ" | sed -nE 's/.*"socials":"([^"]*)".*/\1/p')
as_user2
expect "setNickname -> имя" "^Ник$R\$" "$(GET user/setNickname "name=Ник$R")"
as_guest
expect "getUser: ник сменился" '"username":"Ник'"$R"'"' "$(GET content/getUser "id=$U2")"
expect "ник проекта автора P2 обновился (транзакция по gdpses, forumPosts, users)" '"username":"Ник'"$R"'"' "$(GET search/new channel=0 method=0 "name=ZZT$R-p2")"
as_user2
expect "setResume (кириллица, эмодзи) -> эхо" '^Резюме 🔥' "$(GET user/setResume "name=Резюме 🔥 $R")"
expect "setSocials -> эхо" '^vk.com/zzt' "$(GET user/setSocials "name=vk.com/zzt$R")"
as_guest
out=$(GET content/getUser "id=$U2")
expect "getUser: резюме и соцсети сохранились" '^ok$' "$([[ "$out" == *'Резюме 🔥'* && "$out" == *"vk.com/zzt$R"* ]] && echo ok || echo bad)"
head -c 1000000 /dev/zero | tr '\0' 'R' > "$T/bigres"
as_user2
probe "setResume 1MB (лимита длины нет?)" "$(body -X POST "${H[@]}" "$API/user/setResume.php" --data-urlencode "name@$T/bigres" | head -c 30)"
# восстановление (только если исходные значения без & и \ - иначе ExploitPatch исказит)
for pair in "setNickname|$NICK0" "setResume|$RES0" "setSocials|$SOC0"; do
  ep="${pair%%|*}"; val="${pair#*|}"
  if [[ "$val" != *'&'* && "$val" != *'\'* ]]; then GET "user/$ep" "name=$val" >/dev/null
  else echo "восстанови вручную: user/$ep (исходное: ${val:0:40})"; fi
done
expect "user/devices -> JSON-объект" '^\{' "$(GET user/devices)"
expect "removeDevice: id=abc -> 400" 'Invalid id parameter' "$(GET user/removeDevice id=abc)"
expect "getAccInfo с неверным паролем -> -1" '^-1$' "$(POST user/getAccInfo password=wrong)"

# ---------- 9. PUSH ----------
section "PUSH (sub)"
as_user2
EP="https://fcm.googleapis.com/fcm/send/ZZT$R-a"
expect "sub: нет полей -> -3" '^-3$' "$(POST sub "endpoint=$EP")"
expect "sub: http вместо https -> -2" '^-2$' "$(POST sub "endpoint=http://fcm.googleapis.com/x" p256dh=a auth=b)"
expect "sub: чужой хост -> -2" '^-2$' "$(POST sub "endpoint=https://evil.example/x" p256dh=a auth=b)"
expect "sub: порт 8443 -> -2" '^-2$' "$(POST sub "endpoint=https://fcm.googleapis.com:8443/x" p256dh=a auth=b)"
expect "sub: userinfo -> -2" '^-2$' "$(POST sub "endpoint=https://u@fcm.googleapis.com/x" p256dh=a auth=b)"
expect "sub: 501 символ -> -2" '^-2$' "$(POST sub "endpoint=https://fcm.googleapis.com/$(rep a 500)" p256dh=a auth=b)"
expect "sub: валидный endpoint -> 1 (INSERT)" '^1$' "$(POST sub "endpoint=$EP" p256dh=key1 auth=auth1)"
expect "sub: тот же endpoint -> 1 (upsert, без дубля)" '^1$' "$(POST sub "endpoint=$EP" p256dh=key2 auth=auth2)"
expect "sub: второй endpoint -> 1" '^1$' "$(POST sub "endpoint=https://fcm.googleapis.com/fcm/send/ZZT$R-b" p256dh=k auth=a)"
if [[ "$FULL" == 1 ]]; then
  for i in $(seq 1 18); do POST sub "endpoint=https://fcm.googleapis.com/fcm/send/ZZT$R-l$i" p256dh=k auth=a >/dev/null; done
  expect "sub: сверх 20 подписок -> -2" '^-2$' "$(POST sub "endpoint=https://fcm.googleapis.com/fcm/send/ZZT$R-over" p256dh=k auth=a)"
else info "лимит 20 подписок - только с FULL=1 (после него у юзера2 забит лимит, нужен SQL-чистка ниже)"; fi

# ---------- 10. ПОДПИСКИ НА ПРОЕКТЫ ----------
section "gdps/sub, unsub, subs"
as_user2
expect "sub: id=abc -> -7" '^-7$' "$(GET gdps/sub id=abc)"
expect "sub: нет проекта -> -6" '^-6$' "$(GET gdps/sub id=2147483000)"
expect "sub -> 1" '^1$' "$(GET gdps/sub "id=$C0")"; MADE_SUBS+=("$C0")
expect "sub повторно -> -1" '^-1$' "$(GET gdps/sub "id=$C0")"
expect "subs: проект в списке" '^ok$' "$([[ "$(GET gdps/subs page=0)" == *"ZZT$R-c0"* ]] && echo ok || echo bad)"
expect "unsub -> 1" '^1$' "$(GET gdps/unsub "id=$C0")"
expect "unsub повторно -> -1" '^-1$' "$(GET gdps/unsub "id=$C0")"
expect "unsub: id=abc -> -7" '^-7$' "$(GET gdps/unsub id=abc)"

# ---------- 11. ALARMS ----------
section "alarms"
as_user2
expect "writeAlarm GET -> 0" '^0$' "$(GET send/writeAlarm title=t text=t)"
expect "writeAlarm POST -> 1" '^1$' "$(MP send/writeAlarm "" "title=ZZT$R alarm" "text=тест")"
expect "getAlarms -> JSON" "$JSONRE" "$(GET content/getAlarms page=0)"
expect "getAlarm чужого/несуществующего -> {}" '^\{\}$' "$(GET content/getAlarm id=2147483000)"
expect "deleteAlarm несуществующего -> {}" '^\{\}$' "$(GET send/deleteAlarm id=2147483000)"
info "алярм юзера без priority пишется с userId=0 (виден только админам): удалить SQL-ом ниже"

# ---------- ИТОГ ----------
section "ИТОГО"
nleaks=$(wc -l < "$T/leaks" | tr -d ' '); nerr=$(wc -l < "$T/errtxt" | tr -d ' ')
echo "ИТОГО: PASS=$pass FAIL=$fail LEAKS=$nleaks ERRTXT=$nerr"
echo "LEAKS - паники, пути, ошибки SQL-движка/схемы: смотреть обязательно. ERRTXT - справочно."
echo
echo "Очистка того, что API удалить не умеет (выполнить в sqlite3 на dev-копии):"
cat <<SQL
DELETE FROM soowners    WHERE gdpsId IN (SELECT ID FROM gdpses WHERE title LIKE 'ZZT$R%');
DELETE FROM wikisoowners WHERE wikiId IN (SELECT ID FROM wikis  WHERE title LIKE 'ZZT$R%');
DELETE FROM forumPosts  WHERE title  LIKE 'ZZT$R%' OR forumId = ${F1:-0};
DELETE FROM forums      WHERE ID = ${F1:-0};
DELETE FROM guides      WHERE title  LIKE 'ZZT$R%';
DELETE FROM wikis       WHERE title  LIKE 'ZZT$R%';
DELETE FROM news        WHERE title  LIKE 'ZZT$R%';
DELETE FROM gdpses      WHERE title  LIKE 'ZZT$R%';
DELETE FROM pushs       WHERE endpoint LIKE '%ZZT$R%';
DELETE FROM alarms      WHERE title  LIKE 'ZZT$R%';
SQL
echo "(проекты: ${C0:-?} ${C1:-?} ${C2:-?} ${C3:-?} ${P2:-?}; вики: ${W1:-?} ${W2:-?}; гайды: ${G1:-?} ${G2:-?} ${G3:-?})"
