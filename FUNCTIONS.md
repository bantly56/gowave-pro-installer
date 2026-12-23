# Функции установщика / Installer reference

[Инструкция](README.md) · [English guide](README.en.md) · [Журнал изменений / Changelog](CHANGELOG.md)

Справочник относится к [gowave-pro.sh](gowave-pro.sh). Встроенные функции не являются публичным API: оператор запускает команды ниже, а не вызывает функции напрямую. / The functions are internal; use the commands below.

## GoWave: подготовка TLS / TLS setup

- Проверка фронтенда: отдельные каталоги устанавливаются с 0755, затем проверяется чтение index.html от имени gowave. / Explicit frontend directory modes and service-account read check.
- `gw_prepare_acme_webroot`: выставляет 0755 только для управляемых каталогов ACME, отклоняет симлинки и небезопасных владельцев. / Sets explicit permissions on managed ACME directories only, rejects unsafe owners and symlinks.
- `gw_probe_http01`: проверяет выдачу временного открытого файла для обоих доменов на локальном Nginx; удаляет пробу и останавливает Certbot при ошибке. / Verifies local HTTP-01 responses for both names, cleans up and stops certificate issuance on failure. Not an external DNS check.

## Профили 3x-ui / 3x-ui profiles

- Выбор пары DNS-имён проверяет оба адреса, не подставляет сторонний сайт в SNI и выпускает сертификат на оба имени. / The hostname selector checks both names and uses the verified VPN name for REALITY SNI.
- Локальный API создаёт один стартовый аккаунт, четыре профиля и проверяет ссылки на публичный TCP 443. / The local API creates one starter client and four profiles, then verifies their published endpoints.
- Публичные подписки Happ/Mihomo обслуживаются по HTTPS; встроенный выбор маршрутизации не затрагивает настройки Xray на сервере. / HTTPS serves the Happ and Mihomo subscriptions; the client routing selector does not alter server rules.

## Выбор панели / Panel selection

- `choose_panel`: показывает выбор GoWave, 3x-ui или выход. Запускается только без аргументов. / Prompts for GoWave, 3x-ui or exit, only when invoked without arguments.
- `run_packaged_3xui`: использует локальную копию точной версии или скачивает готовый модуль для архитектуры VPS; проверяет закреплённый SHA-256 в приватном временном каталоге перед запуском. / Uses the exact cached or downloaded architecture-specific module and executes only a verified temporary copy.
- `module_cache_dir`, `module_cache_read`, `module_cache_write`: проверяют владельца и права кэша, исключают симлинки при чтении, сверяют размер и SHA-256, сохраняют проверенную сборку атомарно. / Validate root ownership and permissions, reject symlinks on read, verify size and digest, and cache atomically.

## Команды / Commands

| Команда | Что делает / What it does |
| --- | --- |
| `--help` | Показывает справку, ничего не меняет. / Displays help without changing the host. |
| `--check` | Проверяет систему, зависимости и свободные локальные порты; не устанавливает пакеты и не проверяет DNS. / Checks system, dependencies and local listeners without installing anything or checking DNS. |
| `--list-routing-profiles` | Показывает все варианты Happ и Mihomo в порядке мастера. / Lists all Happ and Mihomo choices in wizard order. |
| `--check-happ-profile FILE` | Проверяет локальный JSON или deeplink Happ без установки и печатает только размер заголовка. / Validates a local Happ export offline and prints only its header size. |
| `--list-happ-profiles` | Показывает каталог без скачивания и установки. / Lists the named profiles without downloading or installing anything. |
| `--check-dns PANEL SUB VPS_IP [VPS_IP_2]` | Сверяет DNS обоих доменов с указанными адресами. Не подтверждает доступность портов извне. / Matches both names against the supplied IPv4/IPv6 addresses, without testing external reachability. |
| `--check-ip VPS_IP [VPS_IP_2]` | Сверяет один или два IP со списками Cheburcheck. Без установки и без root. / Looks up one or two IPs with Cheburcheck; does not install anything or need root. |
| `--check-replace` | Ищет поддерживаемые панели, службы, контейнеры и конфигурации Nginx. Ничего не останавливает и не переносит. / Inventories the previous stack without stopping or moving anything. |
| Без аргументов / No arguments | Ставит панель, локальную ноду и подписки на чистый VPS после подтверждения. / Deploys the panel, local node and subscription page on a clean VPS after confirmation. |
| `--replace-panels` | После проверки DNS и подтверждения сохраняет старую установку и разворачивает новую без импорта пользователей, ключей или подписок. / Archives a recognized deployment and starts a fresh install without migrating data. |
| `--test-renewal` | Запускает пробное продление Certbot только для сертификата GoWave. Новый боевой сертификат не устанавливается. / Runs Certbot's dry run for the GoWave lineage only. |
| `--install-xray-editor` | Ставит сверенную по SHA-256 сборку без запуска службы. / Installs a checksum-pinned local editor without starting a service. |
| `--status [--json]` | Локальные проверки без вывода секретов. / Runs redacted local health checks. |
| `--backup` | Сохраняет SQLite и доступные конфиги в приватный архив рядом с SHA-256. / Writes a private archive of SQLite and available configuration with a SHA-256 sidecar. |
| `--verify-backup FILE` | Проверяет контрольную сумму, манифест и SQLite, не восстанавливая данные. / Verifies digest, manifest and SQLite without restoring data. |
| `--prepare-restore FILE` | Извлекает проверенную копию в отдельный приватный каталог, не изменяя панель. / Stages a verified backup in a private directory without changing the live installation. |

## Bash: управление запуском / Execution

| Функция | Назначение / Purpose |
| --- | --- |
| `die()` | Пишет ошибку в stderr и завершает запуск с кодом 1. / Reports the error to stderr and exits with status 1. |
| `supports_install_os()` | Разрешает только Debian 12, Ubuntu 24.04 и Ubuntu 26.04 по `ID` и `VERSION_ID`. / Allows only Debian 12, Ubuntu 24.04 and Ubuntu 26.04 by OS ID and version. |
| `check_resolute_packages()` | На Ubuntu 26.04 после подтверждения обновляет индексы APT и симулирует установку зависимостей до остановки служб; пакеты не устанавливает. / After confirmation on Ubuntu 26.04, refreshes APT indexes and simulates dependency installation before stopping services; installs no packages. |
| `usage()` | Печатает параметры запуска. / Prints the command-line options. |
| `phase_print()` | Выводит название текущего этапа, не перенаправляя весь вывод в лог. / Prints a phase label without redirecting the full console output. |
| `check_dns_plan()` | Запускает DNS-проверку с лимитом 30 секунд. Требует два разных домена и точное совпадение обоих наборов адресов с ожидаемыми. / Runs a bounded DNS check and requires both distinct names to resolve to exactly the expected address set. |
| `check_chebur_ip()` | Проверяет публичные адреса, затем запрашивает Cheburcheck по HTTPS с таймаутом и выводит только итог сверки. / Validates public IPs, makes a bounded Cheburcheck HTTPS lookup and prints only the verdict. |
| `offer_chebur_ip_check()` | Запрашивает согласие после выбора доменов; использует уже введённые IP или предлагает их ввести. Не блокирует установку. / Opt-in after domain selection; reuses known IPs or asks for them. Does not gate installation. |
| `lock_installer()` | Берёт локальную блокировку `flock` в `/run/gowave-pro`. Срабатывает для установки и замены, не для других установщиков. / Blocks concurrent runs of this installer; it does not coordinate with other installers. |
| `check_ports()` | Проверяет, что после подготовки свободны TCP 80, 443 и 18501–18503. Не меняет фаервол. / Checks the local required TCP ports without changing the firewall. |
| `on_exit()` | Возвращает исходный код выхода, удаляет временные файлы и, если граница отката ещё не пройдена, вызывает `rollback_preflight()`. / Preserves the exit code, removes temporary files and invokes rollback only before the upstream boundary. |

## Bash: замена и восстановление / Replacement and recovery

| Функция | Назначение / Purpose |
| --- | --- |
| `replacement_plan()` | Собирает список распознанных старых компонентов. При неизвестном активном конфиге Nginx отказывается от действий. / Inventories recognized components and refuses unrecognized active Nginx configurations. |
| `archive_path()` | Записывает намерение перенести путь, затем переносит его в резервную папку, сохраняя исходную структуру. / Records move intent and moves the path under the backup directory at its original relative location. |
| `prepare_replacement()` | Сохраняет конфигурацию Nginx, состояния служб и Docker, останавливает старый стек и убирает распознанные файлы с рабочих путей. Docker-тома не удаляет. / Captures service and container state, stops the old stack and archives recognized files without deleting Docker volumes. |
| `rollback_preflight()` | Возвращает перенесённые файлы, состояние служб, правила перезапуска Docker и рабочий Nginx. Не перезаписывает уже занятые пути; записывает итог в `phase`. / Restores files and runtime state where possible, refuses occupied destinations and records the outcome. |

**Граница отката.** Автооткат работает только до запуска штатного установщика GoWave. После этой границы для полного возврата нужен снимок VPS. / After the upstream installer starts, use a VPS snapshot for full recovery.

## Встроенный Python и расширения GoWave / Embedded helpers and upstream extensions

| Функция | Назначение / Purpose |
| --- | --- |
| `domain()` | Нормализует DNS-имя и проверяет допустимые имена и длины меток. / Normalizes and validates a DNS name. |
| `addresses()` | Читает набор IPv4/IPv6 через системный резолвер VPS. / Reads addresses via the VPS resolver. |
| `fmt()` | Выводит отсортированный список IP для сообщения об ошибке. / Formats a sorted IP set for diagnostics. |
| `replace()` (Python) | Меняет только один ожидаемый фрагмент закреплённого upstream-скрипта; если структура не совпала, останавливается. / Changes one expected anchor in the pinned upstream installer and stops on a mismatch. |
| `gw_transport_ids()` | Сохраняет идентификаторы четырёх входов из GoWave API и останавливается, если ожидаемого набора нет. / Obtains the four expected inbound IDs from the GoWave API. |
| `gw_transport_hosts()` | Регистрирует TLS-хосты WebSocket, XHTTP и gRPC на публичном TCP 443. Проверяет совпадение уже существующей записи. / Provisions the three TLS hosts and validates matching existing entries. |
| `extended_configure_node()` | Штатная функция GoWave с изменениями: передаёт локальной ноде все четыре входа и ждёт запуска их портов. / Upstream function adapted to activate and check all four inbounds on the local node. |

Расширения также добавляют маршруты Nginx и привязывают четыре входа к группе **Gowave Reality**. Остальные функции штатного установщика относятся к [upstream GoWave](https://github.com/aaaSaZaN/gowave), а не к этому файлу. / The extensions also add Nginx routes and assign the inbounds to the **Gowave Reality** squad. Other vendor functions live upstream.

## Эксплуатация / Operations

| Функция | Назначение / Purpose |
| --- | --- |
| `runtime_domain()` | Читает только имя домена из конфигурации, не выполняя и не раскрывая её. / Reads one allowlisted domain setting without sourcing or disclosing the config. |
| `extended_stage_site()` | Разворачивает локальную HTML-страницу GoWave Pro без скачивания внешних шаблонов. / Installs the local GoWave Pro HTML page without fetching external cover templates. |
| `runtime_panel_path()` | Читает и проверяет только путь панели. / Reads and validates the dashboard path without sourcing its configuration. |
| `open_install_receipt()` | Создаёт приватный канал для новых учётных данных без сохранения именованного файла. / Opens an unlinked, private handoff for fresh credentials. |
| `print_install_receipt()` | После проверок выводит адреса и новые данные доступа только в текущий терминал. / Displays addresses and fresh access credentials only in the controlling terminal after checks. |
| `status_record()` | Записывает название и результат проверки, скрывает её сырой вывод. / Records check ID and outcome while suppressing raw output. |
| `status_listener()` | Проверяет TCP-прослушивание, для внутренних портов требует IPv4 loopback. / Checks TCP listeners and requires IPv4 loopback for internal ports. |
| `status_certificate()` | Проверяет фактический локальный TLS по SNI и срок более 14 дней. / Verifies the served certificate with hostname, trust and 14-day validity. |
| `status_https()` | Требует HTTP 200 от локального HTTPS API панели или HTTP 204 от CORS страницы подписок; переадресация не принимается. / Requires HTTP 200 from panel health or HTTP 204 from subscription CORS; rejects redirects. |
| `status_node_firewall()` | Проверяет активное правило nftables для порта 2222, не выводя конфигурацию. / Checks the active nftables guard for port 2222 without exposing the configuration. |
| `runtime_app_port()` | Читает и проверяет порт панели без исполнения файла окружения. / Reads and validates the panel port without sourcing the environment file. |
| `fetch_verified_bootstrap()` | Скачивает только по HTTPS, сверяет закреплённый хеш и проверяет синтаксис. / Downloads over HTTPS and verifies both the pinned digest and shell syntax. |
| `run_packaged_preflight()` | Проверяет SHA-256 готового Linux-модуля и запускает его до изменений служб. / Verifies the pinned Linux module digest and runs it before changing services. |
| `prepare_verified_bootstraps()` | Готовит проверенный установщик ноды и, если нужен, Docker до остановки сервисов. / Prepares verified node and optional Docker bootstraps before stopping services. |
| `status_renew_timer()` | Считает проверку успешной, если активен один из таймеров Certbot. / Accepts either active systemd renewal timer. |
| `resource_report()` | Снимает локальные показатели ресурсов без панели, сети или записи конфигурации. / Reads local resources without a panel, network, or configuration writes. |
| `status_report()` | Собирает локальные проверки в текст или JSON; ненулевой выход при сбое. / Emits a text or JSON report and exits nonzero on failures. |
| `backup_tool()` | Запускает создание или проверку архива с ограничением времени. / Dispatches timed backup creation or validation. |
| `plain_file()` | Проверяет обычный файл и отказывает символическим ссылкам. / Checks for a regular file without symlink indirection. |
| `db_check()` | Открывает копию SQLite только для чтения и запускает `quick_check`. / Runs SQLite quick_check on a read-only copy. |
| `archive_hash()` | Вычисляет SHA-256 архива потоково. / Streams an archive through SHA-256. |
| `verify_bundle()` | Сверяет SHA-256, допустимые имена и типы файлов, манифест и SQLite. Не распаковывает произвольные пути и не восстанавливает панели. / Checks the checksum, allowlisted archive members, manifest and SQLite without restoring the panel. |
| `make_bundle()` | Делает онлайн-копию SQLite, собирает поддерживаемые конфиги, проверяет архив и сохраняет его в приватной папке. / Takes an online SQLite snapshot, packages supported configs and publishes the verified private archive. |
| `private_backup_dir()` | Проверяет, что каталог принадлежит root, не является ссылкой и имеет права 0700. / Requires a root-owned, non-symlink backup directory with mode 0700. |
| `prepare_restore()` | Копирует архив во временную приватную папку, проверяет его и извлекает только разрешённые файлы в отдельный каталог. / Freezes, verifies and stages only allowlisted files; does not modify live paths. |

## Профили установки / Install-time profiles

| Функция | Назначение / Purpose |
| --- | --- |
| `make_free_domains()` | Проверяет публичный IPv4 и генерирует случайную пару имён в разрешённой DNS-зоне. / Validates a public IPv4 and generates paired names in an allowed DNS zone. |
| `find_free_domains()` | Пробует sslip.io, затем xip.nz; возвращает первую пару, для которой оба имени указывают ровно на IPv4 VPS. / Tries sslip.io then xip.nz and accepts only a pair resolving exclusively to the VPS IPv4. |
| `select_install_domains()` | Даёт выбрать свои или случайные имена, проверяет DNS до установки и возвращает к меню, если проверка не пройдена. / Lets the user pick custom or random names, checks DNS before installation, and returns to the menu on failure. |
| `select_install_profiles()` | Сохраняет выбор режима ресурсов и предварительно проверяет выбранный профиль Happ. / Selects resource settings and validates the chosen Happ profile before installation. |
| `make_profile()` | Собирает стандартный профиль Happ для полного VPN, LAN или RU-доменов. / Builds the full VPN, LAN-direct or RU-domain-direct Happ profile. |
| `unique_object()` | Отклоняет повторяющиеся JSON-ключи в пользовательском файле. / Rejects duplicate keys in a custom profile. |
| `load_profile()` | Читает локальный JSON-экспорт или декодирует deeplink; не скачивает профиль с произвольного URL. / Reads local Happ JSON or a deeplink without fetching an arbitrary URL. |
| `validate_profile()` | Проверяет обязательные поля, списки правил и HTTPS-адреса геоданных. / Validates required fields, rule lists and HTTPS geodata URLs. |
| `encode_profile()` | Готовит заголовок `routing` и проверяет лимит длины. / Encodes the routing header and enforces its size limit. |
| `happ_specific()` | Распознаёт узкое правило по префиксу `Happ/` в User-Agent. / Identifies a narrowly scoped Happ user-agent rule. |
| `merge_header()` | Обновляет только заголовок `routing` в объекте или массиве заголовков. / Updates only the routing header, preserving other headers. |
| `prepare_rules()` | Готовит SRR к записи: обновляет подходящее правило или вставляет Happ перед резервным правилом. / Prepares an SRR change without modifying unrelated rules. |
| `check_rule()` | Сверяет сохранённый GoWave заголовок. / Verifies the saved header returned by GoWave. |
| `main()` (помощник Happ / Happ helper) | Разводит три действия: генерация профиля, подготовка обновления и проверка результата. / Dispatches profile generation, SRR preparation and saved-state verification. |
| `gw_apply_client_routing()` | Проверяет фактическое первое совпадение в SRR через локальный API, затем сохраняет и перечитывает правило. / Tests first-match behavior in GoWave before committing and reading back the rule. |

Экономный профиль записывает три штатных ключа в `.env` GoWave до запуска панели. Настройки не ограничивают ядро Xray и не меняют сетевые правила. / The lightweight profile sets three supported GoWave environment keys before the panel starts; it does not throttle Xray or change network rules.

Штатная `extended_configure_api()` оставляет создание профиля, хостов и ноды в прежнем порядке, а затем применяет выбранный профиль Happ, если оператор его выбрал. / The upstream API setup preserves the node provisioning order, then applies Happ routing only when selected.

### Каталог Happ / Happ catalog

| Функция | Назначение / Purpose |
| --- | --- |
| `happ_catalog_list()` | Показывает доступные именованные профили и их назначение. / Lists named profiles with short descriptions. |
| `happ_catalog_entry()` | По номеру возвращает закреплённый путь JSON и SHA-256. Не принимает произвольный URL. / Resolves a selection to a pinned JSON path and checksum, never to an arbitrary URL. |
| `fetch_happ_catalog_profile()` | Скачивает только выбранный JSON по HTTPS, проверяет размер и хеш перед обычной проверкой формата Happ. / Fetches only the selected JSON over HTTPS and verifies size and checksum before Happ validation. |

### Подписки Mihomo / Mihomo subscriptions

| Функция | Назначение / Purpose |
| --- | --- |
| `happ_mode_list()`, `mihomo_template_list()` | Формируют меню для мастера и общей команды каталога. / Render the same menus for the wizard and combined catalog. |
| `list_routing_profiles()` | Объединяет меню Happ, именованный каталог Happ и меню Mihomo. / Combines the Happ modes, Happ catalog and Mihomo choices. |
| `emit_happ_helper()` | Возвращает общий валидатор Happ для установки и предварительной проверки. / Provides the shared Happ validator for installation and dry validation. |
| `select_mihomo_template()` | Показывает независимый выбор Mihomo, скачивает только выбранный YAML CatFeth по закреплённой ревизии и сверяет SHA-256. / Offers an independent Mihomo selection and verifies the selected pinned YAML. |
| `gw_bind_mihomo_template()` | Создаёт или находит именованный шаблон Mihomo, записывает YAML, назначает шаблон активному правилу Mihomo и проверяет результат через API панели. / Saves a named template, binds it to the Mihomo response rule and reads it back through the panel API. |

Модуль 3x-ui 1.1.1: `xuiChooseCatalog` предлагает именованный каталог Happ, `xuiReadCatalog` проверяет закреплённый JSON, `xuiEncodeCatalog` формирует заголовок подписки. `xuiHTTPSHTTP01Config` учитывает длинные домены в Nginx; `xuiRenderGateway` сохраняет это при переходе на TLS.

`--status-3xui [--json]` запускает проверенную сборку модуля в режиме локального отчёта. / Runs the verified module in local-report mode. Nonzero exit means a failed check or unavailable diagnostics.

`--tls-3xui [--json]` / `xui_tls_report()`: проверяет фактически отдаваемые сертификаты управляемого Nginx на TCP 443 и, для шлюза, внутреннем 18444, а также HTTP/2 VPN-бэкенда. Не проверяет VPN-трафик, DNS или внешнюю сеть; без раскрытия доменов и ключей. / Verifies actual local TLS handshakes, trust, hostname, expiry and backend HTTP/2; no external traffic or secrets.

`--repair-plan-3xui [--json]` строит локальный план для управляемой установки: настройки не применяются. / Generates a local plan for a managed installation, without applying changes.

`--backup-3xui` сохраняет согласованную копию SQLite без остановки; `--verify-backup-3xui DIR` проверяет копию без восстановления. / Take a consistent online SQLite snapshot, then verify it without restoring.

`--prepare-restore-3xui DIR` проверяет копию и готовит отдельный файл SQLite без подмены рабочей базы. / Validates the backup and stages an independent SQLite file without touching the live database.

## Сравнение с оригинальной панелью / Upstream parity

- `prepare_verified_panel_release()`: скачивает и проверяет бинарник и frontend выбранной закреплённой версии до остановки служб; оригинальному установщику передаёт приватные локальные копии и манифест. / Prefetches independently pinned release assets before touching running services.
- `managed_panel_kind()`, `manage_existing_panel()`: определяют единственную управляемую панель по ожидаемым файлам и меткам; открывают меню обслуживания без переустановки. / Recognize a single managed deployment and expose existing maintenance operations.
- `audit_owned_tree()`, `audit_gowave()`: проверка владельцев, прав и действующих защит systemd, без вывода секретов. / Read-only ownership and service-hardening checks.
- `migration_check_3xui()`: read-only проверка целостности и совместимости копии SQLite 3x-ui с выбранными ограничениями импортёра GoWave. / Backup integrity and selected importer compatibility checks, no migration.
- GoWave Preview: оригинальный dev-644e7af, отдельный явный выбор, проверенные файлы и соответствующий исходный код доступны в релизе. / Unmodified, explicitly selected preview snapshot with corresponding source.

Полный обзор: [UPSTREAM_PARITY.md](UPSTREAM_PARITY.md).

## Дополнительное обслуживание / Extended maintenance

- `backup_catalog()`: безопасный список приватных копий и размеров, без чтения содержимого баз. / Lists private backup metadata without reading database content.
- `config_snapshot_tool()`: копирует только ожидаемые управляемые файлы и разрешённые пары Certbot; проверяет SHA-256, права и соответствие ключа сертификату; автоматического восстановления нет. / Copies only explicit managed files and verified Certbot pairs into a root-only snapshot, validates hashes and TLS pairs; no live restore.
- `network_report()`: read-only сетевые параметры Linux без системной оптимизации. / Local network settings, no tuning applied.
- `restart_managed_panel()`: блокировка, явное подтверждение и перезапуск единственной распознанной панели, проверка службы. / Explicitly confirmed restart of the recognized panel only.

**Preflight 1.0.1:** журнал устанавливается в `/root/gowave-pro-install.log`; проверяются владелец, права, тип и приватность файла, системные права `/var/log` не изменяются. / Validates the private root log and does not change system log directory permissions.

**Preflight 1.0.3:** `check-replace` accepts only the recognized sticky GoWave directory; the normal `check` is repeated after archival and before upstream starts. Managed 3x-ui HTTPS/renewal recognition uses exact normalized fingerprints and rejects changed configurations. Both managed GoWave → GoWave and 3x-ui → GoWave completed live Ubuntu 26.04 amd64 replacement (archive and 4/4 traffic verification). / Только точный управляемый каталог, повторная проверка после архивирования; чужие и изменённые конфиги отклоняются.

**Preflight 1.0.2:** каталоги загрузки релиза и upstream WORK перенесены в приватный `/root`; диск проверяется отдельно от маленького системного `/tmp`. / Distinguishes disk-backed staging from runtime tmpfs.
