#!/bin/bash
# Проверяет собранную «Крышку» целиком. Меняет настройки сна и создаёт пользователя,
# поэтому запускать только на временной машине (GitHub Actions), не на своём Mac.
set -u
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "Только для GitHub Actions"; exit 1; }
SHOTS=${1:-/tmp/kadry}; mkdir -p "$SHOTS"
K="$HOME/Applications/Kryshka.app/Contents/MacOS/Kryshka"
MARK="$HOME/Library/Application Support/Kryshka/sleep-disabled"
T=$(mktemp -d); FAILED=0
ok()  { echo "ок   $1"; }
bad() { echo "НЕТ  $1"; FAILED=1; }
is()  { local n=$1; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }
no()  { local n=$1; shift; if "$@" >/dev/null 2>&1; then bad "$n"; else ok "$n"; fi; }
locked() { [[ "$(ioreg -rd1 -c IOPMrootDomain | awk -F'= ' '/"SleepDisabled"/{print $2}')" == Yes ]]; }
free()   { ! locked; }
wait_for() { local n=$1 s=$2; shift 2; for ((i=0;i<s;i++)); do "$@" && { ok "$n (${i} с)"; return; }; sleep 1; done; bad "$n: не дождался за $s с"; }
start() { "$K" --simulate "$T/sim.json" >"$T/app.log" 2>&1 & APP=$!; }
sim()   { echo "$1" > "$T/sim.json"; }
sw_vers

echo; echo "== Логика"; is "самопроверка" "$K" --selftest
"$K" --snapshot "$SHOTS"; is "снимки панели" test -s "$SHOTS/1-avto-light.png"

echo; echo "== Claude Code в Терминале"
S="$HOME/.claude/sessions"; V="$HOME/.local/share/claude/versions"; mkdir -p "$S" "$V" "$T/bin"
echo 'int sleep(unsigned); int main(){sleep(3000);}' > "$T/s.c"; cc -w "$T/s.c" -o "$V/2.1.999"; cp "$V/2.1.999" "$T/bin/other"
"$V/2.1.999" & C=$!; CLAUDECODE=1 "$T/bin/other" & O=$!; sleep 1
echo "имя процесса: $(ps -o ucomm= -p $C)"
NOW=$(date +%s)000
echo "{\"pid\":$C,\"sessionId\":\"a\",\"name\":\"Терминал\",\"status\":\"busy\",\"statusUpdatedAt\":$NOW}" > "$S/$C.json"
echo "{\"pid\":$O,\"sessionId\":\"b\",\"name\":\"Чужой\",\"status\":\"busy\",\"statusUpdatedAt\":$NOW}" > "$S/$O.json"
"$K" --status | tee "$T/status"
is "сессия с именем-версией видна" grep -q "работает: Терминал" "$T/status"
no "чужой процесс не принят за Claude" grep -q "Чужой" "$T/status"
kill $C $O; rm -f "$S/$C.json" "$S/$O.json"

echo; echo "== Права администратора (обычный пользователь)"
sudo sysadminctl -addUser ktest -password "$(uuidgen)" >/dev/null 2>&1; cp "$K" /tmp/kr; chmod 755 /tmp/kr
as() { sudo -u ktest -H "$@"; }
no "без разрешения сон не запретить" as sudo -n /usr/bin/pmset -a disablesleep 1
as /tmp/kr --helper install > "$T/install.sh"; cat "$T/install.sh"
is "установка разрешения" sudo sh "$T/install.sh"
is "все правила sudo исправны" sudo visudo -c
is "запрет сна включается" as sudo -n /usr/bin/pmset -a disablesleep 1
wait_for "macOS показывает запрет" 5 locked
no "другая настройка pmset закрыта" as sudo -n /usr/bin/pmset -a sleep 0
no "другая команда закрыта" as sudo -n /usr/bin/id
is "сброс при загрузке: задание исправно" sudo launchctl bootstrap system /Library/LaunchDaemons/local.kryshka.reset.plist
wait_for "сброс при загрузке: запрет снят" 5 free
sudo launchctl bootout system/local.kryshka.reset
"$K" --helper install | sudo sh; is "разрешение для основного пользователя" test -f /etc/sudoers.d/kryshka

echo; echo "== Приложение"
sim '{"jobs":1,"temperature":30.0,"percent":80,"onPower":true}'; start
wait_for "Claude работает: сон запрещён" 15 locked
is "пометка на диске есть" test -f "$MARK"
sim '{"jobs":1,"temperature":46.0,"percent":80,"onPower":true}'
wait_for "46°: запрет снят" 15 free
no "пометка убрана" test -f "$MARK"
kill $APP; wait $APP 2>/dev/null; sleep 2
sim '{"jobs":1,"temperature":30.0,"percent":80,"onPower":true}'; start
wait_for "снова запрещён" 15 locked
sim '{"jobs":1,"temperature":30.0,"percent":15,"onPower":false}'
wait_for "15 % без зарядки: запрет снят" 15 free
sim '{"jobs":1,"temperature":30.0,"percent":80,"onPower":true}'
wait_for "зарядка подключена: снова запрещён" 15 locked
kill -9 $APP; wait $APP 2>/dev/null
wait_for "приложение убито: сторож снял запрет" 15 free
start; wait_for "новый запуск: запрещён" 15 locked
kill -STOP $APP; wait_for "приложение зависло: сторож снял запрет" 80 free
kill -CONT $APP; wait_for "отвисло: снова запрещён" 15 locked
pkill -9 -x Kryshka; sleep 2; is "убиты и приложение, и сторож: запрет остался" locked
sim '{"jobs":0,"temperature":30.0,"percent":80,"onPower":true}'; start
wait_for "следующий запуск убрал старый запрет" 15 free
sudo pmset -a disablesleep 1; sleep 12; is "чужой запрет не трогает" locked; sudo pmset -a disablesleep 0
kill $APP; wait $APP 2>/dev/null; sleep 2
echo "-- кнопки"; "$K" --uitest | tee "$T/ui"
is "кнопки переключают режим" grep -q "Включён: панель открыта, режим on, состояние manual" "$T/ui"
sleep 2; is "после выхода сон обычный" free

echo; echo "== Удаление разрешения"
"$K" --helper remove | sudo sh
no "правило удалено" test -e /etc/sudoers.d/kryshka
no "задание удалено" test -e /Library/LaunchDaemons/local.kryshka.reset.plist
echo; echo "== Журнал"; tail -60 "$HOME/Library/Logs/Kryshka.log"; cat "$T/app.log"
echo; [[ $FAILED == 0 ]] && echo "ВСЁ ПРОШЛО" || echo "ЕСТЬ ОШИБКИ"
exit $FAILED
