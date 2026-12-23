# Журнал изменений / Changelog

[Функции / Function reference](FUNCTIONS.md) · [Установка](README.md) · [English guide](README.en.md)

При каждом изменении установщика добавляйте запись: что изменилось, для чего это нужно, затронутые команды или функции и как проверяли. Новые или изменённые функции также описывайте в `FUNCTIONS.md`; изменения поведения установки отражайте в обеих инструкциях. / For installer changes, record what changed, why, affected commands or functions, and verification. Keep the function reference and both user guides in sync.

> **Публичный журнал / Public changelog.** Здесь описываем новые изменения без исходников и патчей. Наработки, помеченные «В разработке», не входят в публичный установщик. Действующая команда установки не меняется. / This log describes new work without publishing source or patches. Items marked “In development” are not in the public installer. The existing installation command is unchanged.

## 2026-12-23 · Безопасная замена панелей / Safer panel replacement · Installer 1.0.1 Stable

- Исправлено распознавание собственного двухдоменного HTTPS-шлюза 3x-ui, включены только проверенные конфиги и собственные службы продления TLS. Изменённые и чужие vhost/units отклоняются, перед остановкой выполняется повторная проверка.
- Preflight 1.0.3: режим `check-replace` принимает только точный управляемый каталог GoWave `root:gowave` с sticky-правами 1770 и ожидаемыми владельцами конфигурации, базы и бинарника; обычная чистая установка по-прежнему запрещает запись группы. После архивирования выполняется обычная проверка до запуска upstream.
- Replacement archives the exact managed 3x-ui HTTPS configs, renewal job and certificate state. No migration of old users or keys; auto-rollback remains limited to the period before launching upstream.
- Offline regression tests cover both HTTPS gateway styles, unexpected configs, permissions, symlinks, archive gate and repeat plan. Live Ubuntu 26.04.1 amd64: managed GoWave → GoWave and 3x-ui → GoWave both completed with old database/config/TLS archives preserved, all local checks passing, external HTTPS login and Happ/Mihomo subscriptions, and real 4/4 VPN transport requests returning HTTP 200 after each replacement. Temporary clients removed after tests. ARM64 runtime, other OS versions and other legacy layouts not live-tested.

## 2026-12-23 · Stable installer / Проверка на живом VPS

- На реальном VPS с Ubuntu 26.04.1 LTS amd64 проведены чистые установки обеих панелей: HTTPS-вход, обе подписки, 4/4 транспорта на каждой; проверены резервные копии, TLS и диагностика. Preview остаётся экспериментальным; ARM64 и автозамена не проверены живым тестом.
- GoWave v1.5.0 (commit `15cdcf6`) and 3x-ui v3.12.0 (module 1.1.5) completed clean installs on Ubuntu 26.04.1 LTS amd64, 1 CPU / 956 MiB RAM.
- Both panels: external HTTPS login, Happ and Mihomo subscriptions, real client traffic via REALITY, WS, XHTTP and gRPC (4/4 HTTP 200 on each).
- Local diagnostics, TLS, backup integrity, isolated restore staging and config snapshots passed. All four public offline test suites passed.
- Stable components: 3x-ui module 1.1.5, preflight 1.0.2, Xray Config Studio 1.0.0. Superseded pre-releases are retained for history; the upstream Preview remains experimental.
- ARM64, other OS versions, custom names, IPv6 and automatic panel replacement have not completed a live test cycle. This is not a full security audit.

## 2026-12-23 · Проверка HTTP-01 перед выпуском TLS / HTTP-01 precheck

- GoWave: каталог интерфейса теперь явно доступен на чтение пользователю службы, после запуска проверяется доступ к index.html; симлинки отклоняются. / Explicit frontend directory modes and service-account read check.
- GoWave: права управляемых каталогов ACME выставляются явно, включая запуск из оболочки с `umask 077`. Небезопасные каталоги и симлинки отклоняются.
- Перед обращением к центру сертификации проверяется выдача временного файла Nginx для обоих доменов через локальный HTTP; файл удаляется после проверки.
- Offline fixtures: strict umask, both names, HTTP 403, symlink rejection and probe cleanup. External DNS and CA issuance still require a live installation.

## 2026-12-22 · Снимки конфигурации и обслуживание / Configuration snapshots and operations

- Добавлен `--backup-list [--json]`: список локальных копий и наличие метаданных.
- `--snapshot-config` и `--verify-config-snapshot DIR`: приватный снимок управляемых конфигов, unit-файлов и TLS-пар, системные файлы не подменяются. Базы и ACME-аккаунт сохраняются отдельно. SHA-256 и пары ключей проверяются; снимок содержит секреты.
- `--network-report [--json]`: текущий TCP congestion control, загруженные алгоритмы, qdisc, IPv4/IPv6 forwarding; изменений параметров нет.
- `--restart-panel`: перезапуск только распознанной панели с подтверждением. Не трогает прочие службы.
- Команды добавлены в меню. Самостоятельная реализация без загрузки сторонних установщиков.
- Tests: isolated config and TLS snapshots with private permissions; rejected tampering and symlink escape; catalog, real local network snapshot and mocked confirmed/cancelled service restart. All public offline suites passed; no live VPS change.

## 2026-12-22 · Сравнение с GoWave / Upstream parity

- Добавлен отдельный вариант GoWave Preview dev-644e7af (оригинальная экспериментальная сборка); стабильная v1.5.0 остаётся по умолчанию. Снимок включает официальные изменения интерфейса, доставки OAuth callback и фоновых задач, без копирования backend в private-модуль. Исходный код и лицензия приложены к [снимку](https://github.com/bantly56/gowave-pro-installer/releases/tag/gowave-preview-644e7af).
- Бинарник и frontend обеих версий проверяются по закреплённым SHA-256 до остановки старых служб. Установщик использует локальные проверенные копии.
- Повторный запуск на распознанной панели открывает меню обслуживания. Новые команды: `--manage`, `--audit-gowave [--json]`, `--migration-check-3xui DIR [--json]`. Проверка миграции ничего не импортирует.
- Сравнение возможностей и совместимости: [UPSTREAM_PARITY.md](UPSTREAM_PARITY.md).
- Tests: both architectures' official stable and preview release assets verified; preview amd64 local SQLite/HTTP smoke test; isolated fixtures for release integrity, maintenance selection, protection checks and migration preflight. All public offline suites passed. No live VPS deployment.

## 2026-12-22 · TLS-диагностика 3x-ui / 3x-ui TLS diagnostics

- `--tls-3xui [--json]`: проверка сертификатов, реально отдаваемых управляемым Nginx, включая цепочку доверия, имя и запас срока больше 14 дней. Команда не требует доступа к GitHub и не меняет конфигурацию.
- В режиме HTTPS-шлюза отдельно проверяются TCP 443 для панели и внутренний TLS 18444 для обоих доменов, включая HTTP/2 VPN-бэкенда. Это не тест подключения через REALITY, DNS или внешней сети. Не выводятся домены, пути панели, подписки или пароли.
- Tests: real loopback TLS handshakes in legacy and gateway fixtures; rejected untrusted, wrong-name and expiring certificates, missing HTTP/2, bad stream routes and unsafe or missing configs. No live VPS change. All public offline suites passed.

## 2026-12-22 · Автономное обслуживание 3x-ui / Offline 3x-ui maintenance

- Проверенный модуль сохраняется в приватном кэше VPS; после первого успешного скачивания диагностика, предпросмотр ремонта, копирование и проверка резервных копий больше не зависят от доступности GitHub, пока используется та же закреплённая версия.
- SHA-256 проверяется при каждом запуске. Небезопасный кэш игнорируется, повреждённый бинарник не запускается; скачанная проверенная сборка сохраняется атомарно. Версия 3x-ui и настройки панелей не менялись.
- Cache maintenance uses the exact pinned module by architecture and digest. No bypass of integrity verification, no panel restarts.
- Tests: isolated offline run, corrupted binary, changed digest, unsafe permissions and symlinks; all public offline suites. No live VPS change.

## 2026-12-22 · Ресурсы и TLS / Resources and TLS

- `--resources [--json]` показывает логические CPU, load average, доступную RAM, swap, место и свободные inode для /, /var и /opt. Работает без панели, без сети и без sudo. Предупреждения информационные; ничего не оптимизирует автоматически.
- GoWave `--status` дополнительно проверяет фактически отдаваемые Nginx сертификаты обоих имён: доверие, совпадение имени и срок действия больше 14 дней. Данные не отправляются за пределы VPS.
- Added a read-only host resource snapshot for both panels, and verified served TLS certificate validity independently for the GoWave panel and subscription hostname.
- Tests: real loopback TLS with valid, short-lived and wrong-host test certificates; simulated low-memory and low-disk VPS; all public offline suites. No changes were made to a working VPS.

## 2026-12-22 · Надёжность чистой установки / Clean-install reliability

- Проверка чистого VPS останавливает установку при остатках бинарников 3x-ui и файлов systemd GoWave/3x-ui, даже если порты свободны. Ничего не удаляет.
- GoWave: финальная проверка требует активную службу панели, HTTP 200 от локального health API и HTTP 204 от CORS страницы подписок. Переадресация, сбой HTTPS или ошибочный HTTP-код больше не считаются успехом.
- Clean-install guard rejects leftover managed binaries and service files. GoWave's final health verification and `--status` now require HTTP 200 from the local panel health endpoint and HTTP 204 from the subscription preflight, without following redirects.
- Offline fixtures cover stale service files and symlinks, stopped services, redirects, HTTP and TLS failures; all four public test suites passed. No new live VPS installation was performed.

## Xray Config Studio 1.0.0

- Редактор черновиков ставится вместе с GoWave; отдельно доступна `--install-xray-editor`. Импорт, сборка и экспорт не применяют рабочую конфигурацию.
- Loopback-only UI, no uploads or public listener. Tested the builder and validated its output with Xray's configuration test.

## 3x-ui 1.1.5 · Подготовка восстановления / Restore staging

- `--prepare-restore-3xui DIR` проверяет SQLite, SHA-256 и локальные привязки, затем создаёт отдельную папку `restore-*`. Рабочая база не заменяется.
- Verified that official 3x-ui boots from a staged test database and preserves administrator login and both subscription formats in an isolated loopback fixture.

## 3x-ui 1.1.4 · Копия базы / Database backup

- `--backup-3xui` сохраняет согласованный снимок SQLite без остановки панели; `--verify-backup-3xui DIR` проверяет контрольную сумму и SQLite без восстановления.
- Offline tests cover an active WAL writer, permissions, and rejection of corruption and symlinks. Nginx and TLS files are not included.

## 3x-ui 1.1.3 · Предпросмотр ремонта / Repair preview

- Команда `--repair-plan-3xui [--json]` предлагает порядок действий без переустановки: сначала локальная панель, затем Nginx, публичный сертификат, порты и таймер. Не читает базу или приватные ключи и не перезапускает службы.
- Added a read-only repair preview. Offline tests cover healthy and partial deployments, missing or expiring certificates, and rejection of certificate paths outside the managed archive.

## 3x-ui 1.1.2 · Диагностика / Diagnostics

- `--status-3xui [--json]` разделяет проверки панели, подписок, Nginx, портов и таймера продления. Вывод не содержит паролей, доменов или приватных ссылок.
- Added local text/JSON checks without reinstalling. Tested SSH-only, HTTPS, and partially configured gateway cases offline. No live VPS test.

## 2026-12-21 · 3x-ui 1.1.1: длинные домены и каталог Happ / Long domains and Happ catalog

- Исправлена проверка Nginx для двух длинных имён. Мастер отдельно показывает этапы установки пакетов, проверки HTTP, выпуска сертификата и настройки подписок.
- В мастере 3x-ui доступен тот же каталог из шести профилей Happ, что в GoWave. Выбор из каталога не меняет Mihomo и серверные правила Xray.
- Fixed Nginx validation for two long hostnames and added progress for package setup, HTTP, certificate issuance and subscriptions.
- 3x-ui offers the same six named Happ profiles as GoWave. Catalog choices do not change Mihomo or Xray server rules.

## 2026-12-21 · Автоматические профили 3x-ui / Automatic 3x-ui profiles

- Два проверенных имени выбираются в мастере: домен панели и домен VPN. Можно ввести оба своих или сгенерировать пару бесплатных. SNI REALITY совпадает с доменом VPN. / Choose two verified hostnames during setup: one for the panel and one for the VPN. Use your own pair or generate a free pair. REALITY SNI matches the VPN name.
- Мастер создаёт четыре входящих на общем публичном TCP 443, стартового клиента и персональные подписки Happ и Mihomo. / Creates four VPN profiles sharing public TCP 443, one starter client, and personal Happ and Mihomo subscriptions.
- В мастер добавлен выбор клиентских правил маршрутизации; серверные правила Xray не меняются. / The wizard offers client subscription routing without changing server-side Xray routing.

## 2026-12-21 · Подтверждение запуска 3x-ui / 3x-ui install confirmation

- Последний вопрос использует `1` для запуска или `0` для отмены. Непонятный ввод вызывает повторный вопрос, а не «Установка отменена». / The final prompt uses `1` to install or `0` to cancel. Unrecognized input is prompted again.
- Проверены оба подтверждения в Linux-псевдотерминале, включая CR/LF, вставку, повторный ввод и отмену. / Both confirmations were exercised in a Linux PTY with CR/LF, pasted input, retry and cancellation.

## 2026-12-21 · Подтверждение HTTPS 3x-ui / 3x-ui HTTPS confirmation

- `1` включает HTTPS, `2` оставляет только SSH, `0` отменяет установку. Пустой или нераспознанный ввод вызывает повторный вопрос. / `1` enables HTTPS, `2` selects SSH only, `0` cancels installation. Blank or unrecognized input is prompted again.
- Проверенный публичный адрес выводится первым, а ошибка DNS, сертификата или Nginx явно отделена от успешной локальной установки. / The verified public URL is printed first; DNS, certificate or Nginx failures are reported separately from local panel success.
- Проверены обычные ответы, CRLF, пустой ввод, управляющие последовательности и отказ. / Offline tests cover plain responses, CRLF, blank input, terminal escape sequences and cancellation.

## 2026-12-21 · Выбор панели / Panel selection

- Прежняя команда предлагает GoWave или 3x-ui. Ничего не устанавливается без подтверждения, существующие панели не заменяются через это меню. / The existing command offers GoWave or 3x-ui. Installation requires confirmation; the menu does not replace existing panels.
- Для 3x-ui загружается готовый модуль с закреплённой контрольной суммой; исходники модуля не входят в публичный релиз. / The 3x-ui option downloads a checksum-pinned module. The public release contains no module source.
- При установке обе панели предлагают бесплатные проверяемые имена или свои домены. В режиме 3x-ui SSH-туннель остаётся доступен, если не удалось выпустить сертификат. / Both panels offer validated free hostnames or custom hostnames during setup. In 3x-ui mode, the SSH tunnel remains available if certificate issuance fails.
- Выбор и проверка модуля тестируются офлайн. / The selector and module verification are tested offline.

## 2026-12-21 · Готовый модуль проверки / Compiled preflight module

- Перед установкой и переустановкой проверяются владелец и права системных путей GoWave, символические ссылки и свободное место. / Installation and replacement now check ownership, permissions, symlinks and free space.
- Прежняя команда сама скачивает сборку для Linux amd64 или arm64, сверяет закреплённый SHA-256 и останавливается при ошибке до отключения служб. / The existing command downloads an amd64 or arm64 build, verifies the pinned SHA-256, and aborts before stopping services on failure.
- `--check`, `--status` и `--help` модуль не скачивают. В релизе только готовые файлы, без исходников модуля. / Check-only, status and help do not download the module. Releases contain built assets, not the module source.

## 2026-12-21 · Усиление защиты / Installer hardening

- **Что изменилось / Changed:** закреплены установщики Docker и ноды; виртуальные хосты GoWave не пишут журнал доступа; новый профиль блокирует приватные сети. / Pins both bootstraps, disables GoWave vhost access logs and blocks private networks in new profiles.
- **Диагностика / Diagnostics:** `--status` проверяет loopback панели и Nginx и активное правило защиты порта ноды; распаковка резервной копии проверяет запас диска. / Checks panel and Nginx loopback bindings and the active node firewall; adds free-space checks during archive handling.
- **Проверено / Verified:** офлайн-проверки хешей, генерации конфигурации, диагностики и восстановления. Действующие VPS не меняются при скачивании. / Offline verification of digests, config rendering, diagnostics and restore; download does not modify existing hosts.

## 2026-12-21 · Сайт GoWave Pro / GoWave Pro landing page

- **Что изменилось / Changed:** оригинальная статическая страница GoWave Pro и одноимённая строка в мастере вместо внешнего генератора сайта. / Adds a first-party static GoWave Pro page and installer phase message, replacing the external site generator.
- **Проверено / Verified:** офлайн-проверка создания и повторного запуска, отказа от перезаписи чужого каталога и отсутствия загрузок. / Offline tests cover creation, repeat runs, refusal to overwrite an existing unrelated directory, and no downloads.

## 2026-12-21 · Данные входа в конце установки / End-of-install access details

- **Что изменилось / Changed:** после проверки Nginx, ноды, HTTPS и автопродления один блок выводит сайт, панель, подписки и сгенерированные логин и пароль. / After health checks, one block prints the website, dashboard, subscription page and generated login credentials.
- **Конфиденциальность / Privacy:** пароль не выводится раньше времени и не пишется в журнал установщика; итоговый блок идёт прямо в управляющий терминал. / The password is not printed early or written to the installer log; the receipt goes directly to the controlling terminal.
- **Восстановление / Recovery:** если вывод пропущен, используйте `gowave cli` для просмотра логина и смены пароля. / If the receipt is missed, use `gowave cli` to find the username and reset the password.

## 2026-12-21 · Запуск одной командой и проверка доменов / One-command launch and DNS checks

- **Быстрый старт / Quick start:** одна команда скачивает скрипт. Он проверяет VPS и открывает мастер с вопросами только после успеха. / One command downloads the script; it checks the VPS before opening the interactive wizard.
- **Домены / Domains:** если DNS случайной пары sslip.io не совпадает с IPv4 VPS, мастер автоматически пробует xip.nz; свои имена также проверяются перед установкой. / If the random sslip.io pair fails DNS validation, the wizard tries xip.nz; it also validates custom hostnames before installation.
- **Проверено / Verified:** офлайн-тесты выбора DNS-зоны, отказа обеих зон и возврата в меню; реальная выдача TLS не проверялась. / Offline fixtures cover fallback, both providers failing, and return to the menu; live TLS issuance was not tested.

## 2026-12-21 · Ubuntu 26.04 LTS

- **Что изменилось / Changed:** установщик допускает Ubuntu 26.04 Resolute, включая 26.04.x. Debian 12 и Ubuntu 24.04 сохранены. / Adds Ubuntu 26.04 Resolute (including point releases), retaining Debian 12 and Ubuntu 24.04.
- **Предварительная проверка / Preflight:** после подтверждения на 26.04 проверяет разрешение зависимостей APT до остановки старых служб. / On 26.04, checks APT dependency resolution after confirmation and before stopping services.
- **Проверено / Verified:** офлайн-проверки выбора ОС и успешного/неуспешного разрешения пакетов на заглушках. Полный прогон на VPS ещё не подтверждён. / Offline OS selection and package preflight fixtures passed; live VPS deployment is not yet verified.

## 2026-12-21 · Автопроверки / Continuous integration

- **Что добавлено / Added:** GitHub Actions проверяет синтаксис Bash и запускает три офлайн-набора тестов при изменениях в `main` и в запросах на слияние. / Runs Bash syntax and all three offline test suites on pushes and pull requests to `main`.
- **Что не делает / Limits:** не разворачивает панель и не обращается к VPS или API Cheburcheck. / Does not deploy the panel or contact any VPS or the Cheburcheck API.

## 2026-12-21 · Предпросмотр маршрутизации / Routing preview

- **Что добавлено / Added:** общий список Happ и Mihomo, офлайн-проверка локального экспорта Happ и вывод размера заголовка без раскрытия его содержимого. / Combined catalog and offline Happ export validation with redacted header-size reporting.
- **Как работает / How it works:** команда и установщик используют один валидатор; каталог показывает те же меню, что мастер. / The CLI and installer share a validator, and the catalog reuses the wizard menus.
- **Проверено / Verified:** офлайн-тесты списка, валидных JSON/deeplink, ошибочных и слишком больших профилей. Панель не запускалась. / Offline catalog and export fixtures, including invalid and oversized inputs; no panel deployment.

## 2026-12-21 · Проверка IP через Cheburcheck / Cheburcheck IP lookup

- **Что добавлено / Added:** `--check-ip` и необязательная проверка публичного IPv4/IPv6 в мастере. / Standalone IP blocklist lookup and opt-in installer prompt for public IPv4/IPv6.
- **Как работает / How it works:** запрашивает только публичные списки, не запускает сканирование и не меняет маршрутизацию. / Queries public blocklist data only, with no active scans or routing changes.
- **Проверено / Verified:** офлайн-тесты команды и мастера на подставных ответах; установка на VPS не запускалась. / Offline CLI and wizard fixtures with mocked responses; no VPS deployment.


## 2026-12-21 · CatFeth для Mihomo / CatFeth for Mihomo

- **Независимый выбор при установке / Independent install-time choice:** штатный Mihomo или CatFeth Quantum Direct, Quantum Proxy, Quantum Direct iOS. Все прежние варианты Happ сохранены. / GoWave default or one of three CatFeth variants; existing Happ presets remain available.
- **Настройка панели / Panel setup:** выбранный YAML скачивается у автора, сверяется по SHA-256 и сохраняется как именованный шаблон. Правило Mihomo использует его для обычных персональных подписок. / Fetches and verifies the selected YAML, saves a named template and binds it to ordinary Mihomo subscriptions.
- **Авторы / Credits:** добавлены в обе версии README. / Credits added to both READMEs.

## 2026-12-21 · Каталог маршрутизации Happ / Named Happ catalog

- **Что добавлено / Added:** RoscomVPN DEFAULT и WHITELIST, три варианта PinRouting и Happ selective VPN (Kemko). / Six named profiles selectable during installation.
- **Как работает / How it works:** Загружается только выбранный JSON по закреплённой ревизии и сверяется с SHA-256. Профиль применяется тем же механизмом SRR, что и локальный импорт. / Fetches one pinned JSON, verifies its checksum and uses the existing SRR flow.
- **Проверено / Verified:** Получены все шесть закреплённых JSON, совпали хеши, все шесть прошли валидацию и закодировались в заголовок. Рабочий VPS и подключение телефона не проверялись. / All six pinned JSON files matched their hashes and passed header generation; live VPS and phone behavior remain unverified.

## 2026-12-21 · Профили установки / Install profiles

- **Бесплатные автодомены / Automatic DNS names.** Мастер предлагает свои имена или два случайных имени sslip.io по публичному IPv4. DNS проверяется до изменений служб. / Choose your own names or two generated sslip.io names; DNS is checked before modifying services.
- **Экономный режим / Lightweight profile.** Уменьшены конкуренция фоновых задач, частота опроса и размер кеша панели; штатные параметры по-прежнему доступны. / Lower worker concurrency, polling frequency and cache capacity; upstream defaults remain selectable.
- **Маршрутизация Happ / Happ routing.** Штатная, полный VPN, LAN напрямую, RU-домены напрямую и импорт локального профиля. SRR тестируется через GoWave API до записи. Другие клиенты не меняются. / Standard, full VPN, direct LAN, direct RU domains and local Happ import; GoWave tests the match before saving, and other clients are unaffected.
- **Проверено / Verification.** Синтаксис, тесты генерации имён, отклонение закрытых IP, сохранение исходных правил SRR, парсинг импорта и генерация параметров ресурсов. Не запускались рабочая установка, замеры CPU/RAM и подключение телефона. / Offline domain, SRR, import and resource-render tests; no live deployment, resource benchmark or phone test.

## 2026-12-21 · Диагностика и резервные копии / Operator tools

- **Локальный статус / Local status.** `--status` и `--status --json` проверяют службы, Nginx, локальные HTTPS-ответы, Certbot и слушатели, не печатая секреты. / Text and JSON checks for the local deployment without exposing secrets.
- **Копия SQLite / SQLite backup.** `--backup` сохраняет онлайн-снимок базы и конфигурацию без остановки панели. / Archives a consistent live snapshot and configuration without stopping GoWave.
- **Проверка копии / Backup verification.** `--verify-backup` сверяет SHA-256, манифест и SQLite. Не восстанавливает рабочую панель. / Checks the digest, manifest and SQLite without restoring the deployment.
- **Подготовка восстановления / Restore staging.** `--prepare-restore` извлекает проверенные файлы в отдельную приватную папку; работающую панель не трогает. / Stages verified files privately without overwriting the running installation.
- **Проверено / Verified.** `test-operator.py`: копия с подтверждёнными транзакциями в WAL до чекпойнта, приватная распаковка, права архива, изменённый хеш, отказ небезопасному пути внутри архива и JSON без чувствительных полей. Живая установка и внешний трафик не проверялись. / Offline fixtures cover live WAL backup, permissions, checksum mismatch, unsafe archive names and redacted status. No live VPS deployment or traffic checks.

## 2026-12-21 · Стабильность замены / Replacement hardening

[Коммит / Commit](https://github.com/bantly56/gowave-pro-installer/commit/4ed755f5fe59ba8b7ee8ab2240cf730fe57b77d5)

- **DNS до остановки панели / DNS checks before stopping the old panel.** `--check-dns` и `check_dns_plan()` сверяют оба домена с указанными IP. При несовпадении режим замены не отключает старый стек. / A mismatch blocks replacement before the old stack is stopped.
- **Блокировка запуска / Concurrent-run guard.** `lock_installer()` не даёт двум копиям установщика одновременно менять VPS. / Prevents two concurrent installer instances from modifying the host.
- **Откат этапа подготовки / Pre-install rollback.** `prepare_replacement()`, `archive_path()`, `rollback_preflight()` и `on_exit()` записывают этап и восстанавливают предыдущее состояние при сбое до запуска upstream. / Tracks the checkpoint and attempts recovery on failures before upstream execution.
- **Проверка TLS / TLS renewal check.** `--test-renewal` проверяет только сертификат GoWave. / Limits the Certbot dry run to the GoWave certificate.
- **Проверки / Verification.** Синтаксис Bash, генерация upstream в обоих режимах, DNS на тестовых данных и имитация восстановления. Живой VPS не использовался. / Bash syntax, both upstream-render paths, DNS fixtures and simulated recovery; no live deployment.

## 2026-12-21 · Две команды по SSH / Two SSH commands

[Коммит / Commit](https://github.com/bantly56/gowave-pro-installer/commit/407072e9d7fe893b1cd68844b01d6462f158d939)

- В обеих инструкциях первая команда получает файл с GitHub, вторая запускает его. Чистый VPS и замена старой панели описаны отдельно. / Both guides show a download command followed by a separate execution command, with distinct clean-install and replacement examples.

## 2026-12-21 · Чистая замена / Fresh replacement

[Коммит / Commit](https://github.com/bantly56/gowave-pro-installer/commit/42e4cedc9157f2297645c47b79f67d72aa180bbf)

- Добавлены `--check-replace` и `--replace-panels`: предпросмотр и новая установка без импорта старой базы; файлы и Docker-тома не удаляются. / Adds a preview and a clean deployment without importing old data; old files are archived and Docker volumes retained.

## 2026-12-21 · Первый выпуск / Initial publication

[Коммит / Commit](https://github.com/bantly56/gowave-pro-installer/commit/dc6e5c6f18996d64e703275a05252561c22d3900)

- Панель GoWave, администратор, локальная нода, подписки, четыре транспорта на TCP 443 и автоматический HTTPS через Certbot. / GoWave panel, admin, local node, subscriptions, four transports on TCP 443 and automatic HTTPS through Certbot.

## 2026-12-23 · Preflight 1.0.1

- Исправлен отказ на стандартном Ubuntu с `/var/log` root:syslog 0775: журнал установки вынесен в `/root/gowave-pro-install.log`, родитель и файл проверяются, лог создаётся с umask 077; права ОС не меняются. / Fixed Ubuntu preflight without weakening the private-log checks.
- Unit tests cover normal group-writable system log directory, private log, symlink rejection and writable parent rejection. Both architecture binaries are checksum-pinned.

## 2026-12-23 · Preflight 1.0.2

- Fix: GoWave staging directories use private disk-backed `/root`, including upstream WORK; `/tmp` may be a small Ubuntu RAM-backed filesystem. 512 MiB disk floor and 64 MiB runtime temporary space. No mount, quota or system permission changes.

## 2026-12-23 · APT lock and live 3x-ui tests

- GoWave: APT waits up to 300 seconds for the frontend lock instead of aborting immediately during unattended upgrades. System update services and lock files are untouched.
- Live 3x-ui module 1.1.5 fresh install on Ubuntu 26.04 amd64, two HTTPS names, both subscriptions and four real external client transport checks passed; backup, verification and isolated restore staged. Exact modules 1.1.2/1.1.3/1.1.4 confirmed local diagnostics, repair preview and backup, respectively. ARM64 runtime untested.
