#!/bin/bash
# OpenBot na VPS Mikrusa.
# Uzycie: ./chce_openbot.sh
#         ./chce_openbot.sh natywna
#         ./chce_openbot.sh docker
set -euo pipefail

INSTALATOR="https://raw.githubusercontent.com/nightly-labs/openbot/main/scripts/install-server.sh"
COMPOSE_URL="https://raw.githubusercontent.com/nightly-labs/openbot/main/docker/compose.yaml"
SECCOMP_URL="https://raw.githubusercontent.com/nightly-labs/openbot/main/docker/seccomp.json"
KATALOG_DOCKER=/opt/openbot

uzycie() {
    cat <<'EOF'
OpenBot na VPS Mikrusa.

  ./chce_openbot.sh              wypisuje te opcje
  ./chce_openbot.sh natywna      instalacja w systemie (systemd)
  ./chce_openbot.sh docker       kontener Docker

natywna
  Pobiera najnowszy install-server.sh. Instalator sam wciąga pakiety
  wydania (Xvfb, Openbox, GTK, keyring, bubblewrap, socat, git) i włącza
  openbot.service. OpenBot nie nasłuchuje żadnego portu: łączy się sam
  na zewnątrz, a logowanie jest w terminalu (openbot login).

docker
  Stawia ghcr.io/nightly-labs/openbot. Dane zostają w wolumenie.
  Kontener też nie otwiera portu. Logowanie jest w terminalu
  (docker compose exec openbot openbot login).

Obie opcje na końcu wypisują, jak się zalogować i gdzie leżą pliki.
EOF
}

status() { echo -e "\e[0;32m[x] \e[1;32m$1\e[0;0m"; }
warn()   { echo -e "\e[0;33m[!] \e[1;33m$1\e[0;0m"; }
err()    { echo -e "\e[0;31m[!] \e[1;31m$1\e[0;0m" >&2; exit 1; }

sprawdz_srodowisko() {
    if ! command -v apt-get >/dev/null; then
        err "Ten skrypt jest na Ubuntu albo Debiana (apt)."
    fi
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates keyutils >/dev/null

    # --map-root-user: bez mapy uid unshare pada też tam, gdzie nesting jest włączone.
    command -v unshare >/dev/null || err "Brak polecenia unshare (pakiet util-linux)."
    unshare --user --map-root-user true >/dev/null 2>&1 \
        || err "Ten VPS nie otwiera user namespace (nesting). OpenBot bez tego nie wstanie. Wersja 1.0 ma nesting wyłączone."
    # @u, nie sesja: w skrypcie bez PAM sesyjny keyring bywa pusty i `keyctl show` zwraca błąd mimo działającego keyctl.
    keyctl show @u >/dev/null 2>&1 \
        || err "Ten VPS nie ma keyctl. OpenBot trzyma sekrety w keyringu. Wersja 1.0 ma keyctl wyłączone."

    local ram_mb wolne_mb
    ram_mb=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
    wolne_mb=$(df -m --output=avail / | tail -1 | tr -d ' ')
    [[ "$wolne_mb" =~ ^[0-9]+$ ]] || err "Nie umiem odczytać wolnego miejsca na /."
    status "RAM: ${ram_mb} MB, wolne na /: ${wolne_mb} MB"
    if [ "$ram_mb" -lt 1500 ]; then
        warn "OpenBot w spoczynku bierze około 400 MB. Poniżej 1,5 GB RAM zostanie mało zapasu."
    fi
    if [ "$wolne_mb" -lt 2048 ]; then
        err "Instalacja potrzebuje około 2 GB wolnego (paczka, rozpakowanie, potem zostaje ok. 1,1 GB). Wolne: ${wolne_mb} MB."
    fi
}

instaluj_natywnie() {
    if command -v docker >/dev/null && [ -f "$KATALOG_DOCKER/compose.yaml" ] \
        && [ -n "$(docker compose -f "$KATALOG_DOCKER/compose.yaml" ps -aq 2>/dev/null || true)" ]; then
        warn "Na tym VPS już stoi kontener openbot. Dwie kopie na 2 GB RAM będą ciasno."
    fi
    status "Pobieram najnowszy instalator. Pakiety dopisuje sam, z listy tego wydania."
    curl -fsSL "$INSTALATOR" | bash
    command -v openbot >/dev/null || err "Instalator skończył się, a polecenia openbot nie ma."
    systemctl is-active --quiet openbot \
        || err "Usługa openbot nie działa. Zobacz: openbot logs"
}

podsumowanie_natywne() {
    local id linia_ssh
    id=$(hostname | grep -oE '[0-9]+$' || true)
    if [[ "$id" =~ ^[0-9]+$ ]]; then
        linia_ssh="ssh -p $((10000 + 10#$id)) root@$(hostname).mikrus.xyz"
    else
        linia_ssh="ssh root@$(hostname).mikrus.xyz"
    fi
    cat <<EOF

OpenBot stoi jako usługa openbot.service. Nie otwiera portu.
Logowanie i praca idą przez aplikację albo przez terminal. Ruch
wychodzący (GitHub, API, Signal) musi działać.

Jak się zalogować
  ${linia_ssh}
  openbot login
  Podajesz e-mail konta OpenBot i kod z maila. Potem serwer widać
  na openbot.run/app i w aplikacji, na tym samym koncie.
  openbot login --name "nazwa"   nazwa ma 6–32 znaki
  openbot mobile-connect         kod dla aplikacji w telefonie (2 minuty)

Zarządzanie
  openbot status
  openbot logs
  openbot logs -f
  openbot restart
  openbot update
  openbot logout
  systemctl status openbot

Pliki
  program          /opt/OpenBot
  konfiguracja     /opt/OpenBot/hosted/openbot.env
  dane i baza      /var/lib/openbot
  keyring          /srv/openbot-hosted
  kopia keyringu   /srv/openbot-keyring   (tylko root; bez niej dane są nie do otwarcia)

Usunięcie: openbot uninstall
Dane i keyring zostają. Razem z nimi kasuje je:
  userdel --remove openbot && rm -rf /srv/openbot-hosted /srv/openbot-keyring
EOF
}

instaluj_docker() {
    if systemctl is-active --quiet openbot.service 2>/dev/null; then
        warn "Na tym VPS już działa openbot.service. Dwie kopie na 2 GB RAM będą ciasno."
    fi
    if ! command -v docker >/dev/null; then
        status "Instaluję Dockera."
        curl -fsSL https://get.docker.com | sh
    fi
    systemctl enable --now docker >/dev/null 2>&1 || warn "Docker nie wstał przez systemd. Sprawdź: systemctl status docker"
    docker compose version >/dev/null 2>&1 || err "Brak wtyczki docker compose."

    install -d -m 0755 "$KATALOG_DOCKER"
    # Stary plik publikował stronę logowania na porcie Mikrusa. Skasować, zanim compose wstanie.
    rm -f "$KATALOG_DOCKER/compose.mikrus.yaml"
    status "Pobieram compose.yaml i seccomp.json z głównej gałęzi."
    curl -fsSL -o "$KATALOG_DOCKER/compose.yaml" "$COMPOSE_URL"
    curl -fsSL -o "$KATALOG_DOCKER/seccomp.json" "$SECCOMP_URL"

    # seccomp=./seccomp.json jest liczone od katalogu, z którego wołamy compose.
    cd "$KATALOG_DOCKER"
    status "Uruchamiam kontener. Nie otwiera portu."
    docker compose up -d
    sleep 3
    if [ -z "$(docker compose ps --status running -q)" ]; then
        docker compose logs --tail 40 || true
        err "Kontener openbot nie działa."
    fi
}

podsumowanie_docker() {
    cat <<EOF

OpenBot stoi w kontenerze. Nie otwiera portu. Logowanie jest w terminalu,
tym samym e-mailem co na openbot.run/app albo w aplikacji. Dostawcę modelu
podpina się już w aplikacji.

Jak się zalogować
  cd ${KATALOG_DOCKER}
  docker compose exec openbot openbot login
  docker compose exec openbot openbot mobile-connect

Zarządzanie (w ${KATALOG_DOCKER})
  docker compose logs
  docker compose restart
  docker compose pull && docker compose up -d
  Nie wracaj do starszego obrazu: nowsza baza się na nim nie otworzy.

Pliki
  compose i profil   ${KATALOG_DOCKER}/
  dane w kontenerze  /data
    baza i logi      /data/.config/OpenBot
    pliki agentów    /data/OpenBot
    keyring          /data/.local/share/keyrings
  wolumen            openbot_openbot-data
                     zatrzymaj kontener, zanim skopiujesz wolumen

Usunięcie bez kasowania danych:
  cd ${KATALOG_DOCKER}
  docker compose exec openbot openbot logout
  docker compose down
Skasowanie danych: docker volume rm openbot_openbot-data
EOF
}

if [ $# -eq 0 ]; then
    uzycie
    exit 0
fi

[ "$(id -u)" -eq 0 ] || err "Uruchom jako root."

case "$1" in
    natywna|docker) ;;
    *) uzycie; exit 1 ;;
esac

sprawdz_srodowisko

case "$1" in
    natywna)
        instaluj_natywnie
        podsumowanie_natywne
        ;;
    docker)
        instaluj_docker
        podsumowanie_docker
        ;;
esac
