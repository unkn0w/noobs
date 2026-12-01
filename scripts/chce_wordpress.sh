#!/bin/bash
#
# Author: Rafal Masiarek <rafal@masiarek.pl>

set -Eeu
trap 'echo "Installation failed at line $LINENO" >&2' ERR

# Check if you are root
[[ $EUID != 0 ]] && { echo "Please run as root"; exit 1; }

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v apache2ctl >/dev/null 2>&1; then
    if test -f "$script_dir/chce_LAMP.sh"; then
        . "$script_dir/chce_LAMP.sh"
    else
        echo "Skrypt $script_dir/chce_LAMP.sh (https://github.com/unkn0w/noobs/blob/main/scripts/chce_LAMP.sh) jest niezbedny do dzialania"
        exit 8
    fi
fi

# Instalacja wp-cli
wget -q -O /usr/local/bin/wp https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
mkdir -p /etc/bash_completion.d
wget -q -O /etc/bash_completion.d/wp-cli https://raw.githubusercontent.com/wp-cli/wp-cli/master/utils/wp-completion.bash
chmod +x /usr/local/bin/wp
chmod +x /etc/bash_completion.d/wp-cli

wordpress_folder="/var/www/html/wp"
mkdir -p "$wordpress_folder"
chown www-data:www-data "$wordpress_folder"

# Run wp-cli as www-data instead of root - installing WordPress does not need elevated privileges
# runuser (util-linux) is always present, unlike sudo; cd so www-data never inherits an unreadable cwd like /root
wp_cli() {
    (cd "$wordpress_folder" && runuser -u www-data -- env WP_CLI_CACHE_DIR=/dev/null /usr/local/bin/wp --path="$wordpress_folder" "$@")
}

if wp_cli core is-installed 2>/dev/null; then
    echo "WordPress jest juz zainstalowany pod $wordpress_folder. Nic do zrobienia."
    exit 0
fi

if [[ ! -f "$wordpress_folder/wp-load.php" ]]; then
    # FIX: https://github.com/wp-cli/core-command/issues/30#issuecomment-323069641
    wp_cli core download --locale=pl_PL
fi

if [[ -f "$wordpress_folder/wp-config.php" ]]; then
    # wp-config.php already exists - reuse its credentials instead of generating new ones
    DB="$(wp_cli config get DB_NAME)"
    DBPASS="$(wp_cli config get DB_PASSWORD)"
else
    DB="wp_$(openssl rand -hex 6)"
    DBPASS="$(openssl rand -hex 16)"

    mysql -uroot <<SQL
CREATE DATABASE IF NOT EXISTS \`${DB}\`
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

CREATE USER IF NOT EXISTS '${DB}'@'localhost'
    IDENTIFIED BY '${DBPASS}';

GRANT ALL PRIVILEGES ON \`${DB}\`.*
    TO '${DB}'@'localhost';
SQL

    wp_cli config create \
        --dbname="$DB" \
        --dbuser="$DB" \
        --dbpass="$DBPASS" \
        --locale=pl_PL
fi

# Dedicated vhost instead of editing 000-default.conf - keeps the default site intact
# and leaves room for future independent WordPress installs
cat > /etc/apache2/sites-available/wordpress.conf <<APACHECONF
<VirtualHost *:80>
    DocumentRoot ${wordpress_folder}
    <Directory ${wordpress_folder}>
        AllowOverride All
        Require all granted
    </Directory>
    <Directory ${wordpress_folder}/wp-content/uploads>
        <FilesMatch "(?i)\.(php[0-9]?|phtml|phar|phps)$">
            Require all denied
        </FilesMatch>
    </Directory>
</VirtualHost>
APACHECONF

a2dissite 000-default.conf
a2ensite wordpress.conf
apache2ctl -t && systemctl reload apache2

echo "WordPress zainstalowany pod $wordpress_folder."
echo "Nazwa bazy danych: $DB"
echo "Haslo do bazy danych: $DBPASS"
echo "Dokoncz instalacje otwierajac w przegladarce adres IP tego serwera."
