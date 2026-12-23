# Flowseal 2.0.0 → nfqws2 (OpenWrt)

Стандартные стратегии из Windows-бандла [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) **2.0.0**, портированные под формат `nfqws2.conf` OpenWrt-меню (и совместимые с `nfqws2-keenetic`).

Подготовлены [@Nare51](https://github.com/Nare51) с использованием ИИ.

В каталоге **83** `.conf`: **24** стандартных из Flowseal 2.0.0, **44** порта из [kinlay0/zapret2-discord-youtube-strats](https://github.com/kinlay0/zapret2-discord-youtube-strats) v1.2.1, **8** портов из [dea1hwatcher/nfqws2-android](https://github.com/dea1hwatcher/nfqws2-android) (кроме `smart` и `tr_*`), **6** отдельных кастомных конфигов сообщества (`MartinBacker`, `Uvvi2`, `alt4_mod`, `eduncey`, `hardcorp74`, `krushaaa`) и **1** порт из апстрима [rndnaame/nfqws-menu](https://github.com/rndnaame/nfqws-menu) (`rtk_mmsk`).

Формат соответствует службе nfqws2: `NFQWS_BASE_ARGS`, `NFQWS_ARGS`, `NFQWS_ARGS_QUIC`, `NFQWS_ARGS_UDP`, `MODE_LIST` / `MODE_ALL` / `MODE_AUTO`, `NFQWS_EXTRA_ARGS`, `NFQWS_ARGS_IPSET`, `NFQWS_ARGS_CUSTOM` и служебные настройки. Отдельный run.sh не нужен.

## Что заложено в стандартные конфиги

- `ISP_INTERFACE="eth3"`, `IPV6_ENABLED=0` (в кастомных и android-портах встречается `IPV6_ENABLED=1`), `POLICY_NAME="nfqws"`, `POLICY_EXCLUDE=0` (поправьте интерфейс под свой роутер).
- `NFQUEUE_NUM=300`, `USER=nobody`, `CONFIG_VERSION=1`.
- По умолчанию `NFQWS_EXTRA_ARGS="$MODE_AUTO"` (общий профиль работает по `user.list`, `user-extra.list` и автохостлисту `auto.list`) — так во всех Flowseal-пресетах. В android-портах и части legacy-конфигов остаётся `"$MODE_LIST"`.
- `MODE_AUTO` **не должен** содержать `$MODE_ALL`, если `MODE_LIST` уже несёт `--hostlist-exclude` / `--ipset-exclude`: флаг дублируется, и nfqws2 отказывается запускаться (апстрим, issue #42). В конфигах без exclude в `MODE_LIST` — `$MODE_ALL` в `MODE_AUTO` допустим.
- В стандартных пресетах **Flowseal 2.0.0** `NFQWS_ARGS_IPSET` теперь **заполнен** (`ipset.list` + `ipset_exclude.list` + `ipset_exclude-extra.list`, а в `exp` и `fake_tls_auto*` ещё `--hostlist-exclude-domains=fonts.googleapis.com`), а в `NFQWS_ARGS_CUSTOM` оставлены приоритетные `Discord_Media`, `Googlevideo` (в части пресетов), `Youtube` / `Google_ALT5` и `IP_TLS_8443` (legacy-DNS-профили на порту `853` сохранены только в kinlay0/кастомных конфигах).
- Lua: `zapret-lib.lua`, `zapret-antidpi.lua`, `zapret-auto.lua` (синхронизированы с zapret2 v1.0.8 / kinlay0 v1.2.1), а также **6** модулей в `strategies/lua/` (включая `quic-upgrade.lua` для `alt7`, `fake_tls_auto_alt3` и `fake_tls_auto_alt4`; `wssize-compensate.lua` и `wssize-retry.lua`; `fake-switch.lua` для `exp16`; `flowseal-compat.lua`, `zapret-custom.lua` для сторонних/legacy-конфигов).
- Blobs: **51** `.bin` в `strategies/blobs/` (добавлены `quic_initial_www_google_com_{2,3}.bin` и `tls_clienthello_www_google_com_{2,3}.bin`; `ACTIVE_DISCORD` и `ACTIVE_GAME` ссылаются на реальные файлы `quic_initial_steamcommunity_com.bin` и `quic_initial_4pda_to.bin`).
- В OpenWrt-порте Flowseal 2.0.0 нерабочие числовые `pos=1` (отбрасываемые `delete_pos_1` в `zapret-lib.lua` и отклоняемые `fakedsplit`) сдвинуты в `pos=2`.
- Game Filter **выключен**. В конфигах Flowseal 2.0.0 закомментированы примеры `GameFilter_TCP` / `GameFilter_UDP` в `CUSTOM`, а для kinlay0 игровые фрагменты лежат в `game-profiles/*.args`.

Все 76 стандартных стратегий (24 из Flowseal 2.0.0 + 44 из kinlay0 + 8 из nfqws2-android) сохраняют исходные desync-цепочки (с правкой мёртвого `pos=1` → `pos=2` в Flowseal 2.0.0 для корректной работы под Lua API). Для Discord/game используются blobs из BAT 2.0.0, не произвольные alias.

Особенности отдельных стратегий:

- **ALT5** — без отдельного `IP_TLS_8443`; общий `syndata` + `multidisorder` и отдельный профиль `Google_ALT5`.
- **ALT7**, **FAKE TLS AUTO ALT3**, **FAKE TLS AUTO ALT4** — QUIC дополнительно использует `quic-upgrade.lua` (`--lua-desync=quic_upgrade`).
- **EXP** — свой QUIC-профиль без ограничения порта (`--filter-l7=quic`), приоритет у `Googlevideo` и `Youtube`.
- **`k0-alt14` / `alt15` / `alt16` / `syndata`** — порты из kinlay0 v1.2.1 (Windows/winws2; движок синхронизирован с zapret2 v1.0.8). Их Lua-библиотеки побайтово совпадают с нашими, поэтому desync-цепочки перенесены без изменений; у `ip tls` (`80,443,8443`) отдельный 8443-профиль вынесен в `NFQWS_ARGS_CUSTOM`, а для `80/443` добавлены исключения пользовательских списков, чтобы не перехватывать доменные профили. Игровые профили лежат в `game-profiles/{k0-alt14,alt15,alt16,syndata}.args` и **не включаются по умолчанию** (диапазон 1024–65535 ставится только после основных профилей).
- В **`syndata`** включены `--ipcache-hostname=1` / `--ipcache-lifetime=7200`: техника работает на SYN-пакете, когда имя хоста ещё неизвестно. Без кэша адресов доменные списки для этого профиля не сработают. Как и в источнике, это не проверено на роутере.
- Порты kinlay0 с именами, уже занятыми Flowseal (`ALT14`, `EXP`, `FAKE TLS AUTO`, `FAKE TLS AUTO ALT4`, `SIMPLE FAKE*`), сохранены как `k0-*.conf` — оригинальные конфиги Flowseal 2.0.0 не затирались.
- Для kinlay0 добавлены полные блобы `tls_clienthello_firpo_ru.bin` (1830 Б), `tls_clienthello_retext_ai.bin` (1783 Б), `tls_clienthello_steam_chat_com_full.bin` (1889 Б) и `tls_clienthello_teamspeak_com_full.bin` (1892 Б). Заглушки 1100 Б, используемые старыми конфигами, не тронуты.
- `circular` / `circular1` / `circular2`: профиль `ip tls` **не разделён** на 8443 и 80/443 — в нём находятся `--lua-desync=circular` и теги `strategy=N`, дублирование профиля нарушило бы ротацию. `ch_clone` — динамический ключ `tls_client_hello_clone`, а не файл блоба.
- **`exp16`** использует `fake_switch` из `fake-switch.lua`: каждые `max_repeats` ClientHello фейк меняется на случайный `tls_*` блоб из загруженных в `NFQWS_BASE_ARGS`. `random_blob()` отбирает ключи `_G` по префиксу `tls_` с валидным заголовком TLS, поэтому в конфиг включены все 14 `tls_clienthello_*` блобов — без них подмена работать не будет.
- **`circular2`, `exp6`–`exp14`** — новые порты kinlay0 v1.2.1: `circular2` (circular + fakeddisorder + http_hostcase + multidisorder, `strategy=N`), `exp6` (fake + fakedsplit + multisplit), `exp7`/`exp8` (fake + multisplit), `exp9`/`exp10` (fake + hostfakesplit + multisplit), `exp11` (http_domcase + tls_client_hello_clone + wsize/wssize), `exp12` (http_hostcase + multisplit + tcpseg), `exp13` (fakeddisorder + http_hostcase), `exp14` (fake + http_hostcase + multisplit + `send`/`drop` + ipfrag). `ALT14e` в v1.2.1 переименован в `EXP15` без изменения цепочки и остался у нас как `alt14e.conf`.
- Порты из `nfqws2-android` используют списки `ipset_warp.list` / `ipset_twitter.list` (и `zapret-custom.lua` для `fake_disorder.conf`); файлы перенесены в `strategies/lua/` и `strategies/lists/`. Пути `$LUA_DIR`/`$BLOBS_DIR`/`$LISTS_DIR`/`$LOG_DIR` переведены на OpenWrt (`/etc/nfqws2/...` и `/var/log`). `ACTIVE_DISCORD_UDP.bin` / `discord_udp.bin` заменены на идентичный по хэшу `quic_initial_steamcommunity_com.bin`.

## Таблица стратегий

| оригинал | конфиг | техника |
|---|---|---|
| `general.bat` | `general.conf` | базовая (`multisplit pos=2 seqovl=568`) |
| `general (ALT).bat` | `alt.conf` | fake + fakedsplit, ts |
| `general (ALT2).bat` | `alt2.conf` | multisplit seqovl=652 pos=2 |
| `general (ALT3).bat` | `alt3.conf` | fake + hostfakesplit (ya.ru), ts |
| `general (ALT4).bat` | `alt4.conf` | fake + multisplit, badseq +1000 |
| `rtk_mmsk.conf` (upstream) | `rtk_mmsk.conf` | ALT4 AUTO + YT media TCP (`googlevideo`, без `redirector`) |
| `general (ALT5).bat` | `alt5.conf` | syndata + multidisorder 2,midsld |
| `general (ALT6).bat` | `alt6.conf` | multisplit seqovl=681 pos=2 |
| `general (ALT7).bat` | `alt7.conf` | multisplit pos=2,sld+2 seqovl=600 + quic_upgrade |
| `general (ALT8).bat` | `alt8.conf` | fake встроенный, badseq +2 |
| `general (ALT9).bat` | `alt9.conf` | hostfakesplit (ozon.ru), ts+md5sig |
| `general (ALT10).bat` | `alt10.conf` | fake 4pda + sferum, ts |
| `general (ALT11).bat` | `alt11.conf` | fake + multisplit seqovl=661 |
| `general (ALT12).bat` | `alt12.conf` | ALT11 + hostfakesplit для google |
| `general (ALT13).bat` | `alt13.conf` | fake + hostfakesplit (mail.ru), ts; Google hostfakesplit + quic_upgrade |
| `general (ALT14).bat` | `alt14.conf` | Flowseal 2.0.0: fake + multidisorder 2,midsld, badseq -10000 |
| `general (ALT14).bat` | `k0-alt14.conf` | kinlay0: sferum `seqovl=661`, discord.media repeats=8 |
| general (ALT15).bat | `alt15.conf` | kinlay0: discord.media на google `seqovl=681`, repeats=6 |
| general (ALT16).bat | `alt16.conf` | kinlay0: google `seqovl=681`, domain/IP tls на sferum |
| general (SYNDATA).bat | `syndata.conf` | kinlay0: `syndata` + `http_domcase`/`http_hostcase`, нужен ipcache |
| general (ALT14e).bat (EXP15) | `alt14e.conf` | fake + multisplit; seqovl=1830, seqovl=681, seqovl=661 |
| general (CIRCULAR).bat | `circular.conf` | circular + fake + hostfakesplit + http_domcase + http_hostcase; seqovl=661, strategy=N, tls_mod |
| general (CIRCULAR1).bat | `circular1.conf` | circular + fake + hostfakesplit + http_domcase + http_hostcase; seqovl=661, strategy=N, tls_mod |
| general (CIRCULAR2).bat | `circular2.conf` | circular + fake + fakeddisorder + http_hostcase + multidisorder; strategy=N |
| general (DOUBLE FAKE).bat | `double-fake.conf` | fake + multidisorder + multisplit |
| general (DOUBLE FAKE ALT).bat | `double-fake-alt.conf` | fake + multidisorder + multisplit |
| general (DOUBLE FAKE ALT2).bat | `double-fake-alt2.conf` | fake + multidisorder + multisplit |
| general (EXP1).bat | `exp1.conf` | fake + fakedsplit + multidisorder + multisplit; tls_mod |
| general (EXP2).bat | `exp2.conf` | fake + multidisorder + multisplit; seqovl=1892, seqovl=681, tls_mod |
| general (EXP3).bat | `exp3.conf` | fake + multidisorder + multisplit; seqovl=661, tls_mod |
| general (EXP4).bat | `exp4.conf` | fake + multidisorder + multisplit; seqovl=1889, tls_mod |
| general (EXP5).bat | `exp5.conf` | fake + multisplit + tls_client_hello_clone; tls_mod |
| general (EXP6).bat | `exp6.conf` | fake + fakedsplit + multisplit; seqovl=681, seqovl=661 |
| general (EXP7).bat | `exp7.conf` | fake + multisplit; seqovl=681, seqovl=661 |
| general (EXP8).bat | `exp8.conf` | fake + multisplit; seqovl=681, seqovl=661 |
| general (EXP9).bat | `exp9.conf` | fake + hostfakesplit + multisplit; seqovl=681, seqovl=661 |
| general (EXP10).bat | `exp10.conf` | fake + hostfakesplit + multisplit; seqovl=681, seqovl=661 |
| general (EXP11).bat | `exp11.conf` | fake + http_domcase + multidisorder + tls_client_hello_clone + wsize; tls_mod |
| general (EXP12).bat | `exp12.conf` | fake + http_hostcase + multisplit + tcpseg; tls_mod |
| general (EXP13).bat | `exp13.conf` | fake + fakeddisorder + http_hostcase; tls_mod |
| general (EXP14).bat | `exp14.conf` | drop + fake + http_hostcase + multisplit + send |
| general (EXP16).bat | `exp16.conf` | fake + fake_switch + multisplit; seqovl=661, tls_mod |
| general (EXPERIMENTAL TS).bat | `experimental-ts.conf` | fake + multidisorder + multisplit |
| `general (FAKE TLS AUTO ALT4).bat` | `k0-fake-tls-auto-alt4.conf` | kinlay0: fake + multisplit; seqovl=681 |
| general (FAKE TLS AUTO ALT5).bat | `fake-tls-auto-alt5.conf` | fake + multidisorder |
| general (FAKE TLS AUTO ALT6).bat | `fake-tls-auto-alt6.conf` | fake + fakedsplit |
| general (HOSTFAKESPLIT TS).bat | `hostfakesplit-ts.conf` | fake + hostfakesplit |
| general (HOSTFAKESPLIT TS ALT).bat | `hostfakesplit-ts-alt.conf` | fake + hostfakesplit + multisplit; seqovl=1892, seqovl=681, tls_mod |
| general (LEGACY).bat | `legacy.conf` | fake + fakedsplit |
| general (LEGACY10).bat | `legacy10.conf` | fake + multidisorder + multisplit; tls_mod |
| general (LEGACY11).bat | `legacy11.conf` | fake + multisplit; seqovl=681, seqovl=661 |
| general (SIMPLE FAKE ALT3).bat | `simple-fake-alt3.conf` | fake + multidisorder + multisplit |
| general (SIMPLE FAKE ALT4).bat | `simple-fake-alt4.conf` | fake + multidisorder + multisplit |
| general (SINGLE FAKE).bat | `single-fake.conf` | fake + multidisorder + multisplit |
| general (SINGLE FAKE ALT).bat | `single-fake-alt.conf` | fake + multidisorder + multisplit |
| general (EXP).bat | `k0-exp.conf` | fake + hostfakesplit + multisplit; seqovl=681, seqovl=661 |
| general (FAKE TLS AUTO).bat | `k0-fake-tls-auto.conf` | fake + multidisorder; tls_mod |
| general (SIMPLE FAKE).bat | `k0-simple-fake.conf` | fake + hostfakesplit + multisplit |
| general (SIMPLE FAKE ALT).bat | `k0-simple-fake-alt.conf` | fake + multidisorder + multisplit |
| general (SIMPLE FAKE ALT2).bat | `k0-simple-fake-alt2.conf` | fake + multidisorder + multisplit |
| `general (EXP).bat` | `exp.conf` | fake + multisplit pos=2 seqovl=480 (stun2) |
| `general (FAKE TLS AUTO).bat` | `fake_tls_auto.conf` | fake + multidisorder 2,midsld |
| `general (FAKE TLS AUTO ALT).bat` | `fake_tls_auto_alt.conf` | fake + fakedsplit pos=2,sld+2,midsld-1 |
| `general (FAKE TLS AUTO ALT2).bat` | `fake_tls_auto_alt2.conf` | fake + multisplit pos=2, badseq 10000000 |
| `general (FAKE TLS AUTO ALT3).bat` | `fake_tls_auto_alt3.conf` | multisplit pos=2, ts + quic_upgrade |
| `general (FAKE TLS AUTO ALT4).bat` | `fake_tls_auto_alt4.conf` | Flowseal 2.0.0: fake + multidisorder 2,midsld + quic_upgrade |
| general (SIMPLE FAKE).bat | `simple_fake.conf` | fake + Google hostfakesplit, ts |
| general (SIMPLE FAKE ALT).bat | `simple_fake_alt.conf` | только fake, badseq +2 |
| general (SIMPLE FAKE ALT2).bat | `simple_fake_alt2.conf` | только fake (max.ru), ts |
| `strategies/anti_throttle.conf` (android) | `anti_throttle.conf` | Zephyron: fake + multisplit + udplen |
| `strategies/fake_disorder.conf` (android) | `fake_disorder.conf` | TheFirstNoob: fake + fake_disorder + multisplit + tls_fake_disorder (`zapret-custom.lua`) |
| `strategies/nzapret.conf` (android) | `nzapret.conf` | nfqws2-android: fake + multisplit |
| `strategies/rostelecom.conf` (android) | `rostelecom.conf` | Flowseal/zapretgui: fake + hostfakesplit + multidisorder |
| `strategies/universal_v12.conf` (android) | `universal_v12.conf` | Zephyron: fake + multidisorder + multisplit + udplen |
| `strategies/universal_v13.conf` (android) | `universal_v13.conf` | RixyPow: fake + multidisorder + multisplit + udplen |
| `strategies/z2r_rocket.conf` (android) | `z2r_rocket.conf` | IndeecFOX: fake + multidisorder + multisplit + udplen |
| `strategies/z_attacker.conf` (android) | `z_attacker.conf` | GAME-OVER-op: fake + synack + wsize |

## Как ставить (через меню или вручную)

1. Бэкап текущего `/etc/nfqws2/nfqws2.conf` и своих списков.
2. Blobs из `strategies/blobs/` → `/etc/nfqws2/blobs/` (меню при применении стратегии обычно предлагает недостающие).
3. Lua из `strategies/lua/` → `/etc/nfqws2/lua/` (версия библиотек должна соответствовать установленному nfqws2 / zapret2; не подменяйте «чужой» major вслепую).
4. Списки: не затирайте свои `rkn.list`, `auto.list`, `user.list` и exclude пустыми шаблонами. При необходимости объедините домены из комплектных `user.list` / `google.list` со своими.
5. Один выбранный `.conf` → `/etc/nfqws2/nfqws2.conf` (через пункт меню «Выбор стратегии» или вручную). Поправьте `ISP_INTERFACE`.
6. `/etc/init.d/nfqws2-keenetic restart` (OpenWrt) или `/opt/etc/init.d/S51nfqws2 restart` (Entware)

Не запускайте несколько стратегий одновременно.

### Проверка на устройстве (опционально)

Вариант для OpenWrt (пути `/etc/...`):

1. Скопировать `bin\*.bin` из бандла в `/etc/nfqws2/blobs/`.
2. `lists\list-google.txt` → `/etc/nfqws2/lists/google.list`,
   `list-general*.txt` → `user.list`, `list-exclude*.txt` → `exclude.list`,
   `ipset-all.txt` → `ipset.list`, `ipset-exclude*.txt` → `ipset_exclude.list`.
3. Выбранный `.conf` → `/etc/nfqws2/nfqws2.conf`, поправить `ISP_INTERFACE`.
4. `/etc/init.d/nfqws2-keenetic restart`

Вариант с использованием скрипта проверки из `strategies/verification/`:

```sh
sh strategies/verification/check-on-device.sh /etc/nfqws2/nfqws2.conf --dry-run
sh strategies/verification/check-on-device.sh /etc/nfqws2/nfqws2.conf --intercept=0
```

При необходимости: `NFQWS2_BIN=/usr/bin/nfqws2` (для Entware — `/opt/etc/nfqws2/nfqws2.conf` и `/opt/sbin/nfqws2`). Порядок аргументов в проверке: `BASE`, `[CUSTOM --new]`, `UDP`, `QUIC + EXTRA`, `HTTP(S) + EXTRA` (и при непустом `NFQWS_ARGS_IPSET` — дополнительные `QUIC/HTTP(S) + IPSET`).

## Таблица соответствий winws1 → nfqws2

| winws1 | nfqws2 |
|---|---|
| `--dpi-desync=fake,multisplit` | два инстанса `--lua-desync=fake:…` + `--lua-desync=multisplit:…` |
| `--dpi-desync-fake-tls=X.bin` | `--blob=name:@файл` + `fake:blob=name` |
| `--dpi-desync-fake-tls=!` | `fake:blob=fake_default_tls` (встроенный) / legacy blobs |
| `--dpi-desync-fake-tls-mod=rnd,dupsid,sni=X` | `tls_mod=rnd,dupsid,sni=X` |
| `--dpi-desync-fooling=ts` | `tcp_ts=-600000:tcp_ts_up` |
| `--dpi-desync-fooling=md5sig` | `tcp_md5` |
| `--dpi-desync-fooling=badseq` | `tcp_seq=…` (+ ack по схеме порта) |
| `--dpi-desync-split-pos=…` | `pos=…` |
| `--dpi-desync-split-seqovl=N` | `seqovl=N` (или `seqovl=#blobname`) |
| `--dpi-desync-split-seqovl-pattern=X.bin` | `seqovl_pattern=blobname` |
| `--dpi-desync-fakedsplit-pattern=X` | `pattern=X` |
| `--dpi-desync-hostfakesplit-mod=host=X` | `host=X` |
| `--dpi-desync-hostfakesplit-mod=altorder=1` | через `flowseal-compat.lua` |
| `--dpi-desync-repeats=N` | `repeats=N` (на `fake`) |
| `--dpi-desync-cutoff=nN` | `--out-range=<nN` |
| `--dpi-desync-any-protocol=1` | явные payload-профили / `known,unknown` |
| `--filter-l7=discord,stun` | то же + payload `discord_ip_discovery`, `stun` |
| `--wf-tcp=` / `--wf-udp=` | `TCP_PORTS` / `UDP_PORTS` |
| `--hostlist=` / `--ipset=` | `MODE_*` / `NFQWS_ARGS_IPSET` / профили в `NFQWS_ARGS_CUSTOM` |

Числа `seqovl` — ориентированы на размеры блобов: `tls_clienthello_www_google_com.bin` = 681 б,
`tls_clienthello_www_google_com_2.bin` = 717 б, `tls_clienthello_www_sferum_ru.bin` = 661 б, `stun2.bin` = 120 б (в EXP берётся 480 — приставка
длиннее блоба, добивается повторами/нулями).

## Что важно знать

1. **`ts`-фулинг за роутером.** Правит TSval; timestamps генерирует клиентская ОС. На Windows по умолчанию выключены — на клиенте: `netsh interface tcp set global timestamps=enabled`. Стратегии с `ts`: `alt`, `alt3`, `alt9`–`alt13`, `exp`, `fake_tls_auto_alt`, `fake_tls_auto_alt3`, `simple_fake`, `simple_fake_alt2`.

2. **Порядок профилей.** Служба nfqws2-keenetic / OpenWrt собирает командную строку с приоритетом CUSTOM. Поэтому `Discord_Media`, `Googlevideo`, `Youtube` / `Google_ALT5` и `IP_TLS_8443` вынесены в `NFQWS_ARGS_CUSTOM`. По умолчанию в Flowseal 2.0.0 активен `MODE_AUTO` (домены из `user.list` / `user-extra.list` + автохостлист `auto.list`) и заполнен `NFQWS_ARGS_IPSET`; IPv6 в комплекте выключен (`IPV6_ENABLED=0`).

3. **Game Filter** выключен. В Flowseal 2.0.0 примеры закомментированы в `CUSTOM`, для kinlay0 фрагменты лежат в `game-profiles/*.args`. Диапазон 1024–65535 при включении нужно ставить **после** основных профилей и расширить `TCP_PORTS`/`UDP_PORTS`, иначе CUSTOM «съест» чужой трафик.

4. **`altorder`.** Нативный параметр winws1 частично закрывается `flowseal-compat.lua` из `strategies/lua/`. Без него поведение ближе к `altorder=0`.

5. **`syndata` + hostlist** (`alt5`): payload в SYN, имя хоста ещё неизвестно. С `--hostlist` нужна поддержка hostname-cache; в `Google_ALT5` (`alt5.conf`) применяется по доменам `google.list`.

6. **`multidisorder` / `multidisorder_legacy`** слабо помогает против Windows-серверов (`fake_tls_auto`, `alt5`): ОС не перезаписывает буфер перекрывающимся сегментом.

7. **Расхождения с Windows.** Сегментация, MSS, IP ID, TLS без SNI и случайные TLS-поля между winws1 и NFQWS2 могут отличаться. Сохранение методов и чисел ≠ побайтово та же область применения, что в бандле на ПК.

## Проверки комплекта

- Все **83** `.conf` из `strategies/nfqws2/` проходят `sh -n`, раскрытие переменных в POSIX `sh` и согласование ссылок на `blobs/` / `lists/` / `lua/`.
- Ссылки на `lists` / `blobs` в конфигах согласованы с файлами репозитория; **51** исходный `.bin` сверен через [`strategies/blobs/SHA256SUMS`](../blobs/SHA256SUMS).
- Набор из 9 Lua-файлов (`zapret-lib.lua`, `zapret-antidpi.lua`, `zapret-auto.lua`, `zapret-custom.lua`, `flowseal-compat.lua`, `fake-switch.lua`, `quic-upgrade.lua`, `wssize-compensate.lua`, `wssize-retry.lua`) хранится в `strategies/lua/`.
- Результаты: `strategies/verification/results.json`, карта профилей: `profile-map.json`.

Источники: Flowseal 2.0.0; [bol-van/zapret2 v1.0.8](https://github.com/bol-van/zapret2/releases/tag/v1.0.8); структура переменных службы — [nfqws-keenetic common init](https://github.com/nfqws/nfqws-keenetic/blob/master/etc/init.d/common).
