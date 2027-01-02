# Changelog

## [5.28.0](https://github.com/elanthia-online/lich-5/compare/v5.27.0...v5.28.0) (2027-01-02)


### Features

* **all:** Activate WebUI and retire GTK startup ([#1853](https://github.com/elanthia-online/lich-5/issues/1853)) ([732fd15](https://github.com/elanthia-online/lich-5/commit/732fd15a7d77b512fb203c019492e4310bdf0510))
* **all:** add a story component to the WebUI contract ([#2677](https://github.com/elanthia-online/lich-5/issues/2677)) ([1de92c0](https://github.com/elanthia-online/lich-5/commit/1de92c08dfa537aa5c21fb1649b21c27ee30ac08))
* **all:** add the game instance's login code to session descriptors ([#2774](https://github.com/elanthia-online/lich-5/issues/2774)) ([fddffbb](https://github.com/elanthia-online/lich-5/commit/fddffbbbf3c93f67088bd8bb4a16f37e6ca1d5fa)), refs [#2553](https://github.com/elanthia-online/lich-5/issues/2553)
* **all:** Create Character and Refresh Characters in the WebUI launcher ([#2691](https://github.com/elanthia-online/lich-5/issues/2691)) ([2af8d51](https://github.com/elanthia-online/lich-5/commit/2af8d511e3941b62dd0dbfb23ca0d7b2380b8690))
* **all:** let a WebUI page name a text box a click returns to ([#2681](https://github.com/elanthia-online/lich-5/issues/2681)) ([7b04529](https://github.com/elanthia-online/lich-5/commit/7b045296e946192a1c244d1d82a1fd036d64c6b4))
* **all:** let WebUI pages take keys through a keymap facility ([#2667](https://github.com/elanthia-online/lich-5/issues/2667)) ([772ddc8](https://github.com/elanthia-online/lich-5/commit/772ddc88233a4e33c73fc304c88c7763981b11c4))
* **all:** remove, replace or rename GameObj categories from the custom data file ([#2755](https://github.com/elanthia-online/lich-5/issues/2755)) ([88dd024](https://github.com/elanthia-online/lich-5/commit/88dd02420660618fe7b9e35a0c9abe74f494746e))
* **all:** serve SVG images in WebUI ([#2715](https://github.com/elanthia-online/lich-5/issues/2715)) ([d87e0ea](https://github.com/elanthia-online/lich-5/commit/d87e0ea048a8c132139a6b0e99c2314fac63a6fc))
* **all:** share account character rules and spawn generator sessions ([#2690](https://github.com/elanthia-online/lich-5/issues/2690)) ([e5ab653](https://github.com/elanthia-online/lich-5/commit/e5ab6533908ace6748bf9f53f8f388f3dfb3a0d4))
* **all:** suppress the browser context menu on WebUI pages ([#2676](https://github.com/elanthia-online/lich-5/issues/2676)) ([1a10f25](https://github.com/elanthia-online/lich-5/commit/1a10f25e4f84646350430454d7683cdda82ef341))
* **all:** sync multi.lic by default, as go2.lic and map.lic ([#2808](https://github.com/elanthia-online/lich-5/issues/2808)) ([b8d76c8](https://github.com/elanthia-online/lich-5/commit/b8d76c8e844be19fb593753b697439b23f2dab5c))
* **all:** time-driven composite layers (sweep, countdown, shown_from/until) for WebUI ([#2678](https://github.com/elanthia-online/lich-5/issues/2678)) ([7730ab8](https://github.com/elanthia-online/lich-5/commit/7730ab8c300af291e6ca0ce4a89a619cb4737300))
* **dr:** cast? keeps a spell whose target pattern's creature died, with keep_on_target_dead ([#2830](https://github.com/elanthia-online/lich-5/issues/2830)) ([a298c44](https://github.com/elanthia-online/lich-5/commit/a298c44a4907d97387f46a6a34be73b42d474d2c))


### Bug Fixes

* **all:** apply a stale table event or choice to the current tree when its rows are still there ([#2789](https://github.com/elanthia-online/lich-5/issues/2789)) ([b1571d6](https://github.com/elanthia-online/lich-5/commit/b1571d69ce9b2bbded5cb4004e6543efdb1bbeeb))
* **all:** DRC.safe_unpause_list keeps a pause made after its own ([#2800](https://github.com/elanthia-online/lich-5/issues/2800)) ([a605ae9](https://github.com/elanthia-online/lich-5/commit/a605ae9ebc6717968b4ae345edac138ed8891e36))
* **all:** drop detachable-client connections that open with an HTTP request line ([#2750](https://github.com/elanthia-online/lich-5/issues/2750)) ([5cf5b97](https://github.com/elanthia-online/lich-5/commit/5cf5b97ebd42e23a1b35fe06c887795166cd8890))
* **all:** explain refused GemStone Platinum logins ([#2781](https://github.com/elanthia-online/lich-5/issues/2781)) ([39c2df6](https://github.com/elanthia-online/lich-5/commit/39c2df6699d9a0d34fd5ce1957c924f0ceb511b5))
* **all:** glide the wheel and keep the place in WebUI menus and scrolling lists ([#2671](https://github.com/elanthia-online/lich-5/issues/2671)) ([c7fa574](https://github.com/elanthia-online/lich-5/commit/c7fa574046f2c2d928130c83474b9c381e2dce80))
* **all:** GTK shim parity for legacy scripts ([#2424](https://github.com/elanthia-online/lich-5/issues/2424)) ([49e262a](https://github.com/elanthia-online/lich-5/commit/49e262acc9921f22f3f97b86796697ea29f991f4))
* **all:** ignore Gemfile plugins in gem check ([#2761](https://github.com/elanthia-online/lich-5/issues/2761)) ([2a79552](https://github.com/elanthia-online/lich-5/commit/2a795528a715e4e679e4e11e6f4ae5ab44307974))
* **all:** keep a positioned WebUI overlay's size across renders ([#2679](https://github.com/elanthia-online/lich-5/issues/2679)) ([74beea6](https://github.com/elanthia-online/lich-5/commit/74beea69157ed978a8e62bcff9a1a0e97c029908))
* **all:** keep a sent table selection, cursor or checkbox cell through a redraw built before the server applied it ([#2790](https://github.com/elanthia-online/lich-5/issues/2790)) ([6c6188c](https://github.com/elanthia-online/lich-5/commit/6c6188cbd7fc747b1b6c5cf04ce855b4934703f7))
* **all:** keep entry.yaml.bak on WebUI saves ([#2703](https://github.com/elanthia-online/lich-5/issues/2703)) ([bfc6c17](https://github.com/elanthia-online/lich-5/commit/bfc6c1713004721a6584c7066573b9055bea8fd9))
* **all:** keep launcher title bar on a display ([#2733](https://github.com/elanthia-online/lich-5/issues/2733)) ([c26e19b](https://github.com/elanthia-online/lich-5/commit/c26e19b4f1bf3ac59a24329653004b2270282163))
* **all:** keep old picture until new one paints ([#2719](https://github.com/elanthia-online/lich-5/issues/2719)) ([566da40](https://github.com/elanthia-online/lich-5/commit/566da4097650d3956fd079bad21514361ecf4add))
* **all:** keep passwords out of the gem-repair relaunch payload ([#2777](https://github.com/elanthia-online/lich-5/issues/2777)) ([4ce8c6a](https://github.com/elanthia-online/lich-5/commit/4ce8c6a3b7c327a4ec838bea7a8661b447fe3933)), refs [#2408](https://github.com/elanthia-online/lich-5/issues/2408)
* **all:** keep positions of minimized windows ([#2766](https://github.com/elanthia-online/lich-5/issues/2766)) ([a455e3c](https://github.com/elanthia-online/lich-5/commit/a455e3c1cd1eff3145daef90bcb5c5562b713caf))
* **all:** keep WebUI hover tips up through page redraws ([#2675](https://github.com/elanthia-online/lich-5/issues/2675)) ([dec5c34](https://github.com/elanthia-online/lich-5/commit/dec5c34ffb633a4cbd2eea08c2c798fbfe0b9743))
* **all:** keep WebUI wheel notches through redraws ([#2670](https://github.com/elanthia-online/lich-5/issues/2670)) ([d5a243a](https://github.com/elanthia-online/lich-5/commit/d5a243a1dbe8174ac92f1915b79bea7e681fae8c))
* **all:** mark session descriptors with their pid and remove stale ones ([#2773](https://github.com/elanthia-online/lich-5/issues/2773)) ([4a5def6](https://github.com/elanthia-online/lich-5/commit/4a5def6369cbc7e751087c9a7e360935c8fb80e1)), refs [#2552](https://github.com/elanthia-online/lich-5/issues/2552)
* **all:** print command-line startup errors to the terminal ([#2806](https://github.com/elanthia-online/lich-5/issues/2806)) ([b61d933](https://github.com/elanthia-online/lich-5/commit/b61d933b526416db414a15d8c2bca335a6e918f2))
* **all:** rebuild settings-backed UserDefs memos when the YAML changes ([#2763](https://github.com/elanthia-online/lich-5/issues/2763)) ([c17a7c3](https://github.com/elanthia-online/lich-5/commit/c17a7c3b25dbc77a838d774b65ddcc90654c11eb))
* **all:** remove the primary listener's session descriptor when the launch wait ends ([#2772](https://github.com/elanthia-online/lich-5/issues/2772)) ([5bbb5be](https://github.com/elanthia-online/lich-5/commit/5bbb5bef7b663b274072d27a724d27ea16aeeddb)), refs [#2555](https://github.com/elanthia-online/lich-5/issues/2555)
* **all:** reset the interrupt mask on the Script#kill cleanup thread ([#2809](https://github.com/elanthia-online/lich-5/issues/2809)) ([ca0b7ad](https://github.com/elanthia-online/lich-5/commit/ca0b7ad2b4e6141a439a0a226d761a3a77ed4546))
* **all:** restore Accounts table sorting ([#2704](https://github.com/elanthia-online/lich-5/issues/2704)) ([216d1c2](https://github.com/elanthia-online/lich-5/commit/216d1c2854461099c3fec3936b0ce7da85fe60b9))
* **all:** save WebUI launcher window position ([#2711](https://github.com/elanthia-online/lich-5/issues/2711)) ([2b2801f](https://github.com/elanthia-online/lich-5/commit/2b2801f47aed6310208570311f9cc3c43a5eed05))
* **all:** verify the EAccess certificate against a built-in copy ([#2751](https://github.com/elanthia-online/lich-5/issues/2751)) ([ff3b75a](https://github.com/elanthia-online/lich-5/commit/ff3b75a31103eaa2a23d5be538f1a69dac5b9149))
* **all:** WebUI runtime gaps for legacy scripts ([#2423](https://github.com/elanthia-online/lich-5/issues/2423)) ([a98b339](https://github.com/elanthia-online/lich-5/commit/a98b33994d448684a20cf6a9729978f29510b3b8))
* **all:** WebUI token-safe inspect and render log ([#2426](https://github.com/elanthia-online/lich-5/issues/2426)) ([fe3017d](https://github.com/elanthia-online/lich-5/commit/fe3017da5115bc72abb31a6fd9e8c7f4310846ac))
* **dr:** a bare TIE no longer reads a late WEAR "You attach" reply as tied ([#2759](https://github.com/elanthia-online/lich-5/issues/2759)) ([635df6b](https://github.com/elanthia-online/lich-5/commit/635df6bb680bf05a6d7184f9af56ce410fc16046))
* **dr:** check_consumables counts a consumable that reached the hand before the belt untie retry got "Untie what?" ([#2748](https://github.com/elanthia-online/lich-5/issues/2748)) ([9efc99b](https://github.com/elanthia-online/lich-5/commit/9efc99b4094c23b3c12094ac5cd1695e60c86378))
* **dr:** DRC.unpause_all and unpause_all_list keep a pause made after their own ([#2801](https://github.com/elanthia-online/lich-5/issues/2801)) ([bb12c63](https://github.com/elanthia-online/lich-5/commit/bb12c63dc7f5f24e7ce0e786dfc581ac5f0babb1))
* **dr:** DRC.with_scripts_paused undoes its pauses when the caller is killed ([#2802](https://github.com/elanthia-online/lich-5/issues/2802)) ([e4ebf7e](https://github.com/elanthia-online/lich-5/commit/e4ebf7eb6da107aa5edd3489192ccdcdcdc02a2c))
* **dr:** DRCA.cast? treats every sorcerous backlash as a failed cast ([#2814](https://github.com/elanthia-online/lich-5/issues/2814)) ([a608fd1](https://github.com/elanthia-online/lich-5/commit/a608fd17d2df1259604f814348519150c6cfa52d))
* **dr:** DRCC.check_consumables unties a consumable the crafting belt lists instead of buying another ([#2746](https://github.com/elanthia-online/lich-5/issues/2746)) ([cc63af6](https://github.com/elanthia-online/lich-5/commit/cc63af6b7a8a35c8a8219a23a2f469702be9178b))
* **dr:** DRCC.find_recipe2 stops after the read when the chapter lists no such recipe ([#2753](https://github.com/elanthia-online/lich-5/issues/2753)) ([d69a9e7](https://github.com/elanthia-online/lich-5/commit/d69a9e7f2691c48c4c05b85b56389d1c74888fbe))
* **dr:** DRCI.reachable_feed_item? checks every container around the item ([#2770](https://github.com/elanthia-online/lich-5/issues/2770)) ([99f5322](https://github.com/elanthia-online/lich-5/commit/99f5322887c3044711d4a4f90f9bfa032e254688)), refs [#2756](https://github.com/elanthia-online/lich-5/issues/2756)
* **dr:** DRSpells.known_spells lists the apprenticeship spells when SPELLS has no header ([#2765](https://github.com/elanthia-online/lich-5/issues/2765)) ([6a93407](https://github.com/elanthia-online/lich-5/commit/6a9340733418cce9d7f8937ba78e6b11054da821))
* **dr:** gem pouch fill ties after "too valuable to leave untied" ([#2752](https://github.com/elanthia-online/lich-5/issues/2752)) ([240fd8d](https://github.com/elanthia-online/lich-5/commit/240fd8d143c0330208f2951a27d9e465021e4b62))
* **dr:** keep DRCT.walk_to from restarting go2 after the player kills it ([#2779](https://github.com/elanthia-online/lich-5/issues/2779)) ([6273110](https://github.com/elanthia-online/lich-5/commit/627311067e5d43c965964ca4e786fb612eb78979))
* **dr:** release symbiosis only while one is prepared, never confirming a wipe ([#2819](https://github.com/elanthia-online/lich-5/issues/2819)) ([cd040b0](https://github.com/elanthia-online/lich-5/commit/cd040b007110ddb9011e9936b9e40e4814690a49))
* **dr:** wear_item? counts a success reply only once the item is worn ([#2760](https://github.com/elanthia-online/lich-5/issues/2760)) ([1fe3872](https://github.com/elanthia-online/lich-5/commit/1fe387278e6c67b84fa9e2ae22f8a3f842b179f1))
* **gs:** creature profiles for the Giantroad and Crystalhall ([#2817](https://github.com/elanthia-online/lich-5/issues/2817)) ([2e59458](https://github.com/elanthia-online/lich-5/commit/2e594582074b7c07deca572443ed847d1d1dd2b0))
* **gs:** detect Lullabye and knockouts in Status.sleeping? ([#2827](https://github.com/elanthia-online/lich-5/issues/2827)) ([ed7baae](https://github.com/elanthia-online/lich-5/commit/ed7baae87eb64caa8b5474feb1565fd04a4f73a0))
* **gs:** handle ooze engulfment in Spell.cast ([#2757](https://github.com/elanthia-online/lich-5/issues/2757)) ([f5ce12c](https://github.com/elanthia-online/lich-5/commit/f5ce12c90087eb57e996c5faa2701569b8ee1f32))
* **gs:** Stance.change confirms from the stance bar instead of waiting out unknown replies ([#2811](https://github.com/elanthia-online/lich-5/issues/2811)) ([2dd272f](https://github.com/elanthia-online/lich-5/commit/2dd272fad922e69ee0852bb6d05d0d47a25a080f))
* **gs:** support the sorcerer update (minion targets, cursed rolls, 730 combat, resource tracking) ([#2816](https://github.com/elanthia-online/lich-5/issues/2816)) ([eda346e](https://github.com/elanthia-online/lich-5/commit/eda346e06bb6b78e12589a16ffbcf1e063421bbf))
* **gs:** track a group join that also wakes or reveals you ([#2832](https://github.com/elanthia-online/lich-5/issues/2832)) ([4cab32d](https://github.com/elanthia-online/lich-5/commit/4cab32d81f7db5785638333895ce3814711678b4))


### Performance

* **all:** skip repeated WebUI render checks ([#2698](https://github.com/elanthia-online/lich-5/issues/2698)) ([3045f61](https://github.com/elanthia-online/lich-5/commit/3045f6139fe78d379b98ec18bf8e499d05771dcc))


### Refactoring

* **all:** deprecate the SGE/SAL link and install flags ([#2797](https://github.com/elanthia-online/lich-5/issues/2797)) ([1960de3](https://github.com/elanthia-online/lich-5/commit/1960de38af36101856439dfc47b5635417ce5d41))
* **all:** drop the Windows XP branches from the Win32 startup code ([#2793](https://github.com/elanthia-online/lich-5/issues/2793)) ([7653472](https://github.com/elanthia-online/lich-5/commit/765347233c89da80311893efedf341b98f8e0b5e))
* **all:** gate Windows code on Lich.windows?, not defined?(Win32) ([#2795](https://github.com/elanthia-online/lich-5/issues/2795)) ([2020c26](https://github.com/elanthia-online/lich-5/commit/2020c2651a4ede96eba9cb57b234f9f5095e2286))
* **all:** give Lich.msgbox its own Windows MessageBox binding ([#2794](https://github.com/elanthia-online/lich-5/issues/2794)) ([d83da6b](https://github.com/elanthia-online/lich-5/commit/d83da6bc008eecdb0a4d7750b6f4153ca7b3f898))
* **all:** read the SGE launcher and hosts file through win32/registry ([#2796](https://github.com/elanthia-online/lich-5/issues/2796)) ([0251130](https://github.com/elanthia-online/lich-5/commit/02511308394b6ca4d995e591f99ce6083e450aae))
* **all:** Remove retired GTK launcher and account views ([#1855](https://github.com/elanthia-online/lich-5/issues/1855)) ([26d69c5](https://github.com/elanthia-online/lich-5/commit/26d69c506d5045beb0e20fa408e8328a6c280902))
* **all:** Remove retired GTK runtime and credential dialogs ([#1854](https://github.com/elanthia-online/lich-5/issues/1854)) ([940cad6](https://github.com/elanthia-online/lich-5/commit/940cad611450e9847da5a6040b44bf8c5c2e600c))
* **all:** remove the SGE/SAL link flags and retire init.rb's Win32 module ([#2798](https://github.com/elanthia-online/lich-5/issues/2798)) ([0019b96](https://github.com/elanthia-online/lich-5/commit/0019b968d39232b151c45ff7e1c1536a013b7406))

## [5.27.0](https://github.com/elanthia-online/lich-5/compare/v5.26.0...v5.27.0) (2026-12-24)


### Features

* **dr:** add DRCI.stacks_named, carried_named and count_stack to find items by full name and id ([#2688](https://github.com/elanthia-online/lich-5/issues/2688)) ([c22186f](https://github.com/elanthia-online/lich-5/commit/c22186f184d41dc2e43c95a88374ad509470318d))
* **dr:** DRCC.crafting_town picks the town you are in for a script's 'here' ([#2738](https://github.com/elanthia-online/lich-5/issues/2738)) ([844a4df](https://github.com/elanthia-online/lich-5/commit/844a4dfcb7891e7d4e791266edb898c566182e06))
* **dr:** gem pouch fill and tie by id, and no TIE for a pouch already tied ([#2745](https://github.com/elanthia-online/lich-5/issues/2745)) ([34cd642](https://github.com/elanthia-online/lich-5/commit/34cd642fcc6a383d6945288ff1adb8b5c310e53f))
* **dr:** register loot ids from the full room listing ([#2680](https://github.com/elanthia-online/lich-5/issues/2680)) ([7bae916](https://github.com/elanthia-online/lich-5/commit/7bae9161269b9e9e37e126513ad27e07be433c66))
* **gs:** add per-block parsed_at keys to Infomon ([#2687](https://github.com/elanthia-online/lich-5/issues/2687)) ([c556c57](https://github.com/elanthia-online/lich-5/commit/c556c57930d92ad184ae52164d766c62d01ae327))


### Bug Fixes

* **all:** bound the debug-log retention retries and save before caching ([#2697](https://github.com/elanthia-online/lich-5/issues/2697)) ([33266dd](https://github.com/elanthia-online/lich-5/commit/33266dd3665ccb1ba91a6bffb390470b059d7701))
* **all:** exit when the game parser is stuck and its queue is full ([#2709](https://github.com/elanthia-online/lich-5/issues/2709)) ([2546977](https://github.com/elanthia-online/lich-5/commit/2546977c82fe918a2837febc8fdf5542334bcd07))
* **all:** open Script.db and Script.open_file('db3') through Lich.open_sqlite_db ([#2696](https://github.com/elanthia-online/lich-5/issues/2696)) ([935f596](https://github.com/elanthia-online/lich-5/commit/935f5961cb5c5e0048f339efa2d251da52802da3))
* **dr:** turn, read and study the recipe book by id in DRCC.find_recipe ([#2737](https://github.com/elanthia-online/lich-5/issues/2737)) ([9d4bd48](https://github.com/elanthia-online/lich-5/commit/9d4bd48a942379c4495edab458f14c0e6c667cf3))
* **gs:** record CHE from a PROFILE whose Name: line carries a title ([#2717](https://github.com/elanthia-online/lich-5/issues/2717)) ([bae4b57](https://github.com/elanthia-online/lich-5/commit/bae4b575d0215752f343a5a53ee4c27ba64d5488))


### Performance

* **all:** skip timeleft for inactive spells in Spell#active? ([#2672](https://github.com/elanthia-online/lich-5/issues/2672)) ([9b46ebb](https://github.com/elanthia-online/lich-5/commit/9b46ebbb9945179637a8d75e8c85a6b6917f762f))
* **gs:** gate attackerless_line? on pattern literals ([#2666](https://github.com/elanthia-online/lich-5/issues/2666)) ([d077ac7](https://github.com/elanthia-online/lich-5/commit/d077ac72c1330ec73fcad3463e077b93cc94a9b8))


### Documentation

* **all:** document YARD contracts for markup, room display and script helpers ([#2684](https://github.com/elanthia-online/lich-5/issues/2684)) ([741e2ac](https://github.com/elanthia-online/lich-5/commit/741e2ac469f91626a4dc86d2e2aacd59646d7f74))

## [5.26.0](https://github.com/elanthia-online/lich-5/compare/v5.25.1...v5.26.0) (2026-12-16)


### Features

* **all:** add --bypass-gemcheck and LICH_BYPASS_GEMCHECK to skip the gem check ([#2514](https://github.com/elanthia-online/lich-5/issues/2514)) ([8785db7](https://github.com/elanthia-online/lich-5/commit/8785db76aa977421c5ecddba05017acad91cd4cb))
* **all:** add --game-code to --refresh-characters ([#2558](https://github.com/elanthia-online/lich-5/issues/2558)) ([43dd3e7](https://github.com/elanthia-online/lich-5/commit/43dd3e75126422834b9621f89496f66c7921217f))
* **all:** add --prune to --refresh-characters ([#2559](https://github.com/elanthia-online/lich-5/issues/2559)) ([0e1884e](https://github.com/elanthia-online/lich-5/commit/0e1884e5b1435f6bf57d259a84127bef4e998f57))
* **all:** refuse passwords on the command line ([#2536](https://github.com/elanthia-online/lich-5/issues/2536)) ([d11caf1](https://github.com/elanthia-online/lich-5/commit/d11caf11368650db9a8920fdeacbeb95e4611aeb))
* **dr:** add DRCC.repair_replies, one repair-reply loader for crafting scripts ([#2625](https://github.com/elanthia-online/lich-5/issues/2625)) ([a4c8bcd](https://github.com/elanthia-online/lich-5/commit/a4c8bcd6918369c59db709d03e989e8cfdfe9c9f))
* **dr:** add DRCT.order_from_npc_result for wandering NPCs ([#2537](https://github.com/elanthia-online/lich-5/issues/2537)) ([818ec9a](https://github.com/elanthia-online/lich-5/commit/818ec9a38609e2e9ac502c825f64a09b28359e38))
* **dr:** add until_repaired to own-tool repairs, repeating brush and oil until a tool is done ([#2622](https://github.com/elanthia-online/lich-5/issues/2622)) ([615f343](https://github.com/elanthia-online/lich-5/commit/615f3431d5ca858c6b2eaa976129abefdafc8386))
* **dr:** common-items.rb - wear/remove replies from the player's gear entries ([#2397](https://github.com/elanthia-online/lich-5/issues/2397)) ([3612368](https://github.com/elanthia-online/lich-5/commit/36123685af78e662aed804ad6225bda13c35f3f7))
* **dr:** let scripts pick a town's repairer by name with DRCT.town_repairer ([#2624](https://github.com/elanthia-online/lich-5/issues/2624)) ([1238d3c](https://github.com/elanthia-online/lich-5/commit/1238d3c7693e08546d07e103290d9570536d183d))
* **dr:** opt-in room trash before the worn trash can in DRCI.dispose_trash ([#2538](https://github.com/elanthia-online/lich-5/issues/2538)) ([c24c4dd](https://github.com/elanthia-online/lich-5/commit/c24c4dd0a4b0d679406628702ba82d4548d1c9d5))
* **dr:** share the private forge rental protocol in DRCC ([#2534](https://github.com/elanthia-online/lich-5/issues/2534)) ([c7494bb](https://github.com/elanthia-online/lich-5/commit/c7494bb428083249b2719e8896025fecfe8c76b4))
* **gs:** make Shadow Dance waive Silent Strike, Cutthroat and Subdue cost ([#2613](https://github.com/elanthia-online/lich-5/issues/2613)) ([93649d1](https://github.com/elanthia-online/lich-5/commit/93649d1d8c9308535159fc0b4d78e939efeb91b8))
* **gs:** track creature enraged status from CMAN Swiftkick ([#2525](https://github.com/elanthia-online/lich-5/issues/2525)) ([9de3fbc](https://github.com/elanthia-online/lich-5/commit/9de3fbc29c9ecc355f69dde490c1b6818b52fc44))


### Bug Fixes

* **all:** add PipeIO#flush so spawn works in --pipe mode ([#2530](https://github.com/elanthia-online/lich-5/issues/2530)) ([69a4221](https://github.com/elanthia-online/lich-5/commit/69a4221c2cb21ba649996a6f73bbda13d16af1b5))
* **all:** fast-fail EAccess connect timeouts raised as IO::TimeoutError ([#2544](https://github.com/elanthia-online/lich-5/issues/2544)) ([b079a81](https://github.com/elanthia-online/lich-5/commit/b079a818a51cf759e89a9b2da3983ed1c4dadafe))
* **all:** find Ruby's own gems in the native load check, and roll back plugin stubs ([#2549](https://github.com/elanthia-online/lich-5/issues/2549)) ([54936b7](https://github.com/elanthia-online/lich-5/commit/54936b7c1fddd6e3671b0a452a5af976c293d750))
* **all:** forward game-state elements when quiet hides a line ([#2650](https://github.com/elanthia-online/lich-5/issues/2650)) ([c358770](https://github.com/elanthia-online/lich-5/commit/c358770cdb876cc8653ba5eed01c6f5a65941481))
* **all:** ignore the header of an empty EAccess C reply ([#2557](https://github.com/elanthia-online/lich-5/issues/2557)) ([6926fd4](https://github.com/elanthia-online/lich-5/commit/6926fd466284b61de01b924e9b3d72bb7d798c6d))
* **all:** keep a number field's whole selection through a redraw ([#2576](https://github.com/elanthia-online/lich-5/issues/2576)) ([4359bb3](https://github.com/elanthia-online/lich-5/commit/4359bb31c3b48ca0c0f88c57c852bbe43f675462))
* **all:** keep a sent checkbox through a redraw built before the server applied it ([#2606](https://github.com/elanthia-online/lich-5/issues/2606)) ([2b7fd63](https://github.com/elanthia-online/lich-5/commit/2b7fd6301dcb9a6d71993c55e296df4950bd5a68))
* **all:** keep viewer values, drafts and focus on their own control when IDs move ([#2611](https://github.com/elanthia-online/lich-5/issues/2611)) ([2d34cc1](https://github.com/elanthia-online/lich-5/commit/2d34cc17126da4124f1fe5b168d42708543be4e7))
* **all:** leave gem copies outside the Ruby runtime in place during repair ([#2524](https://github.com/elanthia-online/lich-5/issues/2524)) ([7c8d706](https://github.com/elanthia-online/lich-5/commit/7c8d70607cbaca0acff23cfaa40913fd70ad8f1b))
* **all:** make --hosts-file and --hosts-dir choose the hosts file Lich edits ([#2551](https://github.com/elanthia-online/lich-5/issues/2551)) ([cad1104](https://github.com/elanthia-online/lich-5/commit/cad110400d84ce31233f8b55c4d8bb9cbcea0dbc))
* **all:** make scripts wait for a slow frontend instead of ending the session ([#2649](https://github.com/elanthia-online/lich-5/issues/2649)) ([f2ae472](https://github.com/elanthia-online/lich-5/commit/f2ae4721663c6707bf45168cb7246e0ed1e7c339))
* **all:** pause a script's child scripts along with it ([#2647](https://github.com/elanthia-online/lich-5/issues/2647)) ([47f93ad](https://github.com/elanthia-online/lich-5/commit/47f93ad0bc706da19bbf85e196abab7a076c87a1)), closes [#2646](https://github.com/elanthia-online/lich-5/issues/2646)
* **all:** read the ARM64 gem manifest on native Windows ARM64 Ruby ([#2550](https://github.com/elanthia-online/lich-5/issues/2550)) ([0c375d6](https://github.com/elanthia-online/lich-5/commit/0c375d662f394e229ded063328fe63c786850271))
* **all:** render a script's widget writes once, after its callback ([#2572](https://github.com/elanthia-online/lich-5/issues/2572)) ([be842bd](https://github.com/elanthia-online/lich-5/commit/be842bddfd547d93c9c7735ebc2f14f578ca73b9))
* **all:** replace a viewer's queued, unsent render with the newer one ([#2573](https://github.com/elanthia-online/lich-5/issues/2573)) ([b40561a](https://github.com/elanthia-online/lich-5/commit/b40561a1d038ef401d09093f23bb8f4cdaa056c3))
* **all:** resolve Script.exists? like Script.start so custom/&lt;subdir&gt;/ scripts are found ([#2535](https://github.com/elanthia-online/lich-5/issues/2535)) ([bccb2fd](https://github.com/elanthia-online/lich-5/commit/bccb2fda9d57a176388e2924abffaea1d8537571))
* **all:** retry a click refused as stale more than once ([#2574](https://github.com/elanthia-online/lich-5/issues/2574)) ([1e687f9](https://github.com/elanthia-online/lich-5/commit/1e687f9989411cb8c19660a04bf418baf9407afe))
* **all:** retry a stale click only on the control the user clicked ([#2608](https://github.com/elanthia-online/lich-5/issues/2608)) ([59320ab](https://github.com/elanthia-online/lich-5/commit/59320ab4ce797b9716aa4959e772c06aada28f82))
* **all:** say why a gem repair did not run, and tell version repairs from missing gems ([#2545](https://github.com/elanthia-online/lich-5/issues/2545)) ([837ff41](https://github.com/elanthia-online/lich-5/commit/837ff41254e590c6b77fce05b83f62b19a5df9f9))
* **all:** stop resending the whole page with every stale refusal ([#2575](https://github.com/elanthia-online/lich-5/issues/2575)) ([fd05bba](https://github.com/elanthia-online/lich-5/commit/fd05bba6eb0a91594637c66aaa9398b1efce26d5))
* **dr:** ADJUST the held tongs by id in get_adjust_tongs? ([#2532](https://github.com/elanthia-online/lich-5/issues/2532)) ([e1682af](https://github.com/elanthia-online/lich-5/commit/e1682aff7486d0ac6cabe7d48d1e7127f8093fbf))
* **dr:** check the bank balance after a deposit-all ([#2526](https://github.com/elanthia-online/lich-5/issues/2526)) ([7ed0593](https://github.com/elanthia-online/lich-5/commit/7ed059373bcb696f2c712234ab25fb222ca4b097))
* **dr:** common-items.rb - DRCI.remove_item? recognises yanking a sling off a belt ([#2396](https://github.com/elanthia-online/lich-5/issues/2396)) ([b6bc15f](https://github.com/elanthia-online/lich-5/commit/b6bc15f926f4eb07e46a25b74c718a4713be0204))
* **dr:** give each DRCT.walk_to its own recovery flags ([#2659](https://github.com/elanthia-online/lich-5/issues/2659)) ([663f5e4](https://github.com/elanthia-online/lich-5/commit/663f5e41c7fa48ef9aa1d69ad61b531899e37853))
* **dr:** give each fill_gem_pouch_with_container call its own flag ([#2661](https://github.com/elanthia-online/lich-5/issues/2661)) ([6c19067](https://github.com/elanthia-online/lich-5/commit/6c19067eaf43cc17df7879643d7316d07bc1e974))
* **dr:** keep DRCT.walk_to from replacing a paused go2 or stopping another go2 ([#2658](https://github.com/elanthia-online/lich-5/issues/2658)) ([dfb18ac](https://github.com/elanthia-online/lich-5/commit/dfb18acd10c4a0a168682f9d25b6395ce6a0b3fb))
* **dr:** only withdraw or deposit after reaching the town's teller ([#2636](https://github.com/elanthia-online/lich-5/issues/2636)) ([016cca8](https://github.com/elanthia-online/lich-5/commit/016cca8228a2699bf6055b0d369cec4c6661ec1d))
* **dr:** pick the held hand by noun when both hand names contain it ([#2660](https://github.com/elanthia-online/lich-5/issues/2660)) ([3f21947](https://github.com/elanthia-online/lich-5/commit/3f21947e1d77b74679007247b5738c424d288668))
* **dr:** put away a repair supply that lands after its GET timed out ([#2637](https://github.com/elanthia-online/lich-5/issues/2637)) ([376ab7e](https://github.com/elanthia-online/lich-5/commit/376ab7e97a6cd75fc6ce4c5211897c42467588a6))
* **dr:** read the ammo noun from the whole unload release line ([#2639](https://github.com/elanthia-online/lich-5/issues/2639)) ([0b3944b](https://github.com/elanthia-online/lich-5/commit/0b3944b8948f9f53cb9d2d2e304cdc2def9a0b96))
* **dr:** recognize Knife Clan, Chyolvea and Hara'jaal as town names ([#2623](https://github.com/elanthia-online/lich-5/issues/2623)) ([b9926c6](https://github.com/elanthia-online/lich-5/commit/b9926c6ac6cfe8c83c5d023fbe7e6f53f3e47bee))
* **dr:** return or stow the second hand when the first hand fails ([#2618](https://github.com/elanthia-online/lich-5/issues/2618)) ([a01206e](https://github.com/elanthia-online/lich-5/commit/a01206eeb142e6c891f4826b0f60239e583ed33a))
* **dr:** start go2 from DRCT.walk_to as a child of the walking script ([#2645](https://github.com/elanthia-online/lich-5/issues/2645)) ([e88d5cd](https://github.com/elanthia-online/lich-5/commit/e88d5cd6cbd85f926a813d8c7351310bef2d5fbf))
* **dr:** stop a repair give waiting 35 seconds when the repairer wants more coin ([#2617](https://github.com/elanthia-online/lich-5/issues/2617)) ([40c7ed6](https://github.com/elanthia-online/lich-5/commit/40c7ed60d1201f574a2aeb767a99a03a74bc45d8))
* **dr:** stop own-tool repairs leaving tools in hand after a timeout or a missing brush ([#2621](https://github.com/elanthia-online/lich-5/issues/2621)) ([74f0179](https://github.com/elanthia-online/lich-5/commit/74f0179ffe64ab6ce1ab1d9ee16ac1c576b3f1ac))
* **dr:** take kept coins back from the bank teller after depositing, and say when that fails ([#2620](https://github.com/elanthia-online/lich-5/issues/2620)) ([30acd74](https://github.com/elanthia-online/lich-5/commit/30acd7432bf2c04efec91d5cf0e8aea433bdc6b1))
* **dr:** town_repairers returns Integer room ids for quoted ids ([#2638](https://github.com/elanthia-online/lich-5/issues/2638)) ([1917489](https://github.com/elanthia-online/lich-5/commit/191748937c3ec0cbcab0181ed4e0f81d8e63150f))
* **dr:** use the bankbot only in your hometown and count its withdrawal only when the bot confirms it ([#2619](https://github.com/elanthia-online/lich-5/issues/2619)) ([e4c6e21](https://github.com/elanthia-online/lich-5/commit/e4c6e21f041360090c6e231bb10ae4010194d07d))
* **dr:** warn when EquipmentManager cannot stow fallen ammunition ([#2644](https://github.com/elanthia-online/lich-5/issues/2644)) ([a069cc8](https://github.com/elanthia-online/lich-5/commit/a069cc871c615df935db0b870ecce9b96db6fa7c))


### Refactoring

* **all:** name MonitorGeometry's discovery timeout so its spec can shorten it ([#2599](https://github.com/elanthia-online/lich-5/issues/2599)) ([40642fd](https://github.com/elanthia-online/lich-5/commit/40642fdbbd76ef7fcbe7fd2519240582fd9db3a9))


### Documentation

* **dr:** document DRC::Item gear fields and deprecate its leather flag ([#2626](https://github.com/elanthia-online/lich-5/issues/2626)) ([fdcadce](https://github.com/elanthia-online/lich-5/commit/fdcadce4a20c4dc7c0a9bca7d95502f590e285ec))

## [5.25.1](https://github.com/elanthia-online/lich-5/compare/v5.25.0...v5.25.1) (2026-12-02)


### Bug Fixes

* **all:** allow owner/repo:branch in lich5-update --branch for allowlisted owners ([#2422](https://github.com/elanthia-online/lich-5/issues/2422)) ([6965905](https://github.com/elanthia-online/lich-5/commit/696590500728dd2ecfe2965dadbfe8dc4aef6e5e))
* **all:** capture issue_command replies from one hook state machine ([#2421](https://github.com/elanthia-online/lich-5/issues/2421)) ([182c9f3](https://github.com/elanthia-online/lich-5/commit/182c9f3b17ff8a30ca401ab1cde015347de11ec0))
* **all:** clear list highlight after Add/Delete ([#2469](https://github.com/elanthia-online/lich-5/issues/2469)) ([95539c3](https://github.com/elanthia-online/lich-5/commit/95539c35866533ac3ddeac45fa0a4b415a844470))
* **all:** fetch the restricted-recovery baseline tag from upstream on forks ([#2496](https://github.com/elanthia-online/lich-5/issues/2496)) ([fa61223](https://github.com/elanthia-online/lich-5/commit/fa6122380083a55db5e56d654bf2f54178019355))
* **all:** harden lich5-update ahead of 5.26 ([#2430](https://github.com/elanthia-online/lich-5/issues/2430)) ([cc0283b](https://github.com/elanthia-online/lich-5/commit/cc0283b1d6687002321c2453bdc581863e525b50))
* **all:** keep player titles in GameObj.pcs after " and " and status prefixes ([#2481](https://github.com/elanthia-online/lich-5/issues/2481)) ([4b57d31](https://github.com/elanthia-online/lich-5/commit/4b57d31cdf3827bb343c6e203a44790dca0b030c))
* **all:** keep pushStream and popStream tags when quiet drops a line ([#2512](https://github.com/elanthia-online/lich-5/issues/2512)) ([2aed33e](https://github.com/elanthia-online/lich-5/commit/2aed33efa563bda6989902ba39469fe1756d9c93))
* **all:** recommend Ruby 4.0.10 for security fixes ([#2522](https://github.com/elanthia-online/lich-5/issues/2522)) ([71a3cce](https://github.com/elanthia-online/lich-5/commit/71a3cce109c3a6fb6452c57d1d7c503c0ccf4cac))
* **all:** release the Wizard stream buffer at a prompt ([#2511](https://github.com/elanthia-online/lich-5/issues/2511)) ([a1ad534](https://github.com/elanthia-online/lich-5/commit/a1ad53451846b626208981dc73b839f78664a5fc))
* **all:** report Cmd as meta on surface clicks ([#2471](https://github.com/elanthia-online/lich-5/issues/2471)) ([d2fd634](https://github.com/elanthia-online/lich-5/commit/d2fd6341b721ab36c0b9ade4819c479cc538f1dc))
* **all:** resolve open CodeQL code-scanning alerts ([#2488](https://github.com/elanthia-online/lich-5/issues/2488)) ([7daca8e](https://github.com/elanthia-online/lich-5/commit/7daca8e92e52211ee64270a79dc313d74eaf0de4))
* **all:** retry a gem manifest download that a cut compressed stream left partial ([#2517](https://github.com/elanthia-online/lich-5/issues/2517)) ([6b4b679](https://github.com/elanthia-online/lich-5/commit/6b4b67961d2ff0c6997b0a92a65cd56d72228d65))
* **all:** start Windows Lich when the gem manifest cannot be fetched ([#2513](https://github.com/elanthia-online/lich-5/issues/2513)) ([2777e23](https://github.com/elanthia-online/lich-5/commit/2777e232f9aabc3e34dbcf35ddbcb21aa9a5222c))
* **all:** stop SetupFiles leaking file descriptors when a script is killed ([#2456](https://github.com/elanthia-online/lich-5/issues/2456)) ([b805e82](https://github.com/elanthia-online/lich-5/commit/b805e8293dc7968e548f244290119d765832d43f))
* **dr:** read DRRoom.pcs from player links on the Saga-identity stream ([#2472](https://github.com/elanthia-online/lich-5/issues/2472)) ([3e552b4](https://github.com/elanthia-online/lich-5/commit/3e552b4ae58831f5d005eba400fb435db627a056))
* **dr:** tie and untie crafting belt tools by id ([#2510](https://github.com/elanthia-online/lich-5/issues/2510)) ([a67fe48](https://github.com/elanthia-online/lich-5/commit/a67fe48358cfb6142a3816fd0d254aee09b0e485))
* **gs:** credit bleed-out and damage-less kills to the attacker ([#2500](https://github.com/elanthia-online/lich-5/issues/2500)) ([ea0115d](https://github.com/elanthia-online/lich-5/commit/ea0115d44093bc4e7d7686984979e0215b6265ef))
* **gs:** never bind an unlinked target to the next room's creature ([#2508](https://github.com/elanthia-online/lich-5/issues/2508)) ([10408a4](https://github.com/elanthia-online/lich-5/commit/10408a411458e84ceb50c4297212b6abea6c4e0b))
* **gs:** Overwatch 3rd-person reveals and silent strikes; Infomon group check no longer drops them ([#2427](https://github.com/elanthia-online/lich-5/issues/2427)) ([8555d00](https://github.com/elanthia-online/lich-5/commit/8555d0005c5f39ccb22e7a0e1849492a844f8b46))
* **gs:** Overwatch HIDING for the kiramon stalker stepping back into the shadows ([#2497](https://github.com/elanthia-online/lich-5/issues/2497)) ([21411a3](https://github.com/elanthia-online/lich-5/commit/21411a3526feafb0ecd5aec7363c605e673db8a9))
* **gs:** Overwatch kiramon stalker reveals and 3rd-person Thorn Barrier ([#2491](https://github.com/elanthia-online/lich-5/issues/2491)) ([b6580f5](https://github.com/elanthia-online/lich-5/commit/b6580f5cd0989d7486b972c0143fd0d8215a3b0d))
* **gs:** Overwatch missed creature reveal messages ([#2492](https://github.com/elanthia-online/lich-5/issues/2492)) ([757eafb](https://github.com/elanthia-online/lich-5/commit/757eafbec50078f80d4d3fc5b5c84d73d5bfd49f))
* **gs:** recognize creature attacks on you that no def knew ([#2499](https://github.com/elanthia-online/lich-5/issues/2499)) ([c3504b1](https://github.com/elanthia-online/lich-5/commit/c3504b10de4f251d9fd1f3440c176e5286a7b85d))
* **gs:** recognize our own fear cry and give each creature its own roll ([#2502](https://github.com/elanthia-online/lich-5/issues/2502)) ([c3f75ab](https://github.com/elanthia-online/lich-5/commit/c3f75ab82cf4b4c126e008d63a2524e7a51d73f4))
* **gs:** recognize running spells' rounds and whose they are (Sandstorm, Meteor Swarm, Divine Wrath, Volley, Immolation, Tangleweed) ([#2503](https://github.com/elanthia-online/lich-5/issues/2503)) ([aed86bd](https://github.com/elanthia-online/lich-5/commit/aed86bd482235b23c44dda290d0b4fbcd8cc1ae4))
* **gs:** stop filing unlinked creature targets as foreign ([#2501](https://github.com/elanthia-online/lich-5/issues/2501)) ([1ed4562](https://github.com/elanthia-online/lich-5/commit/1ed4562804ca42fe8b981d27713066dd9e7d600b))

## [5.25.0](https://github.com/elanthia-online/lich-5/compare/v5.24.2...v5.25.0) (2026-11-18)


### Features

* **all:** install and update scripts shipped as a gem on GitHub releases ([#2323](https://github.com/elanthia-online/lich-5/issues/2323)) ([1966933](https://github.com/elanthia-online/lich-5/commit/19669330124704fc6c8fef7a2ec1e8eb0e133c42))
* **all:** prompt for master and account passwords instead of taking … ([#2400](https://github.com/elanthia-online/lich-5/issues/2400)) ([8ca9ce0](https://github.com/elanthia-online/lich-5/commit/8ca9ce0291bd12b2910c47709b4d8774db2b0509))
* **all:** prompt for the --add-account password instead of taking it on argv ([#2393](https://github.com/elanthia-online/lich-5/issues/2393)) ([39b55d1](https://github.com/elanthia-online/lich-5/commit/39b55d140984198d668e8fd742a32bfdb0921d23))


### Bug Fixes

* **all:** accept a same-version self-built copy of packages marked self_build_equivalent ([#2412](https://github.com/elanthia-online/lich-5/issues/2412)) ([ccf50d8](https://github.com/elanthia-online/lich-5/commit/ccf50d8a529c41cec9c5947a9e12b4540f88b1bf))
* **all:** accept an optional per-package gem manifest minimum ([#2316](https://github.com/elanthia-online/lich-5/issues/2316)) ([b890c63](https://github.com/elanthia-online/lich-5/commit/b890c635cb35624ebac7c59ec2b23d5be1487a4d))
* **all:** describe a runtime contract for a chosen Windows platform ([#2310](https://github.com/elanthia-online/lich-5/issues/2310)) ([68634cd](https://github.com/elanthia-online/lich-5/commit/68634cdd4b252c62072582b78b9758a92f18a340))
* **all:** don't relaunch one-shot CLI commands after a gem repair ([#2394](https://github.com/elanthia-online/lich-5/issues/2394)) ([5506199](https://github.com/elanthia-online/lich-5/commit/5506199f030a09816b7958e637011879c129f177))
* **all:** extract lich5-update tarballs with a shared Lich::Archive ([#2367](https://github.com/elanthia-online/lich-5/issues/2367)) ([63418bc](https://github.com/elanthia-online/lich-5/commit/63418bc0635e213e8796332a2610379d21510320))
* **all:** extract the gem recovery ZIP in-process instead of through PowerShell ([#2365](https://github.com/elanthia-online/lich-5/issues/2365)) ([37df00c](https://github.com/elanthia-online/lich-5/commit/37df00c0aa2354f618e2dd55953cb2b70e71f9bd))
* **all:** install the SIGCONT handler before showing the password prompt ([#2418](https://github.com/elanthia-online/lich-5/issues/2418)) ([f86f39d](https://github.com/elanthia-online/lich-5/commit/f86f39d638f99389901addc2b3fb760b38ef985d))
* **all:** keep a newer self-built gem instead of repairing it down to the R4L5 build ([#2366](https://github.com/elanthia-online/lich-5/issues/2366)) ([93e13cb](https://github.com/elanthia-online/lich-5/commit/93e13cbe9edbda89ecad1543d637902e1df496d3))
* **all:** keep the missing-gems log for starts that stop, and note the rest in the Lich log ([#2409](https://github.com/elanthia-online/lich-5/issues/2409)) ([4460496](https://github.com/elanthia-online/lich-5/commit/4460496a8102fc31e5903681f43a50ed9195a3c6))
* **all:** lock aarch64-mingw-ucrt so Windows ARM64 resolves the ffi build ([#2363](https://github.com/elanthia-online/lich-5/issues/2363)) ([db08c4e](https://github.com/elanthia-online/lich-5/commit/db08c4ee7691c6315f9755d35d6c3cd10c4a9874))
* **all:** master password off the command line on macOS and readback ([#2403](https://github.com/elanthia-online/lich-5/issues/2403)) ([55900b1](https://github.com/elanthia-online/lich-5/commit/55900b16ad4e8da998e4a781966431d32d3804f4))
* **all:** match a named character in move's "unable to follow" refusal ([#2402](https://github.com/elanthia-online/lich-5/issues/2402)) ([00cb62d](https://github.com/elanthia-online/lich-5/commit/00cb62de037fc0873700b8a6c14cda655c6477d2))
* **all:** name the RubyInstaller gems below their floor and the Ruby to install ([#2410](https://github.com/elanthia-online/lich-5/issues/2410)) ([e83dc2f](https://github.com/elanthia-online/lich-5/commit/e83dc2f1fb6fa4fd6d5c45cf2482fbd3579bf30b))
* **all:** start older Ruby patches on RubyInstaller gems that satisfy the Gemfile ([#2411](https://github.com/elanthia-online/lich-5/issues/2411)) ([fa8199a](https://github.com/elanthia-online/lich-5/commit/fa8199ad26ec339d5a3ca8f700fb48e5f2e695ed))


### Documentation

* **all:** describe ruby_inventory as floors from the oldest Ruby Lich accepts ([#2413](https://github.com/elanthia-online/lich-5/issues/2413)) ([ef9059e](https://github.com/elanthia-online/lich-5/commit/ef9059ea42e062a8838eb16107947da5815dddee))
* **all:** move script-author and protocol docs to the wiki, keep project-operations docs ([#2417](https://github.com/elanthia-online/lich-5/issues/2417)) ([d59113c](https://github.com/elanthia-online/lich-5/commit/d59113ca9333df8bd994712151e1bc9afdef99c1))

## [5.24.2](https://github.com/elanthia-online/lich-5/compare/v5.24.1...v5.24.2) (2026-11-11)


### Bug Fixes

* **all:** start on Windows runtimes the gem manifest does not cover ([#2309](https://github.com/elanthia-online/lich-5/issues/2309)) ([1e520ef](https://github.com/elanthia-online/lich-5/commit/1e520ef5c8801957c9e6ab5706b4f455f92ee4c9))
* **all:** stop tracking logxml.lic, which left the scripts repo ([#2315](https://github.com/elanthia-online/lich-5/issues/2315)) ([8237b10](https://github.com/elanthia-online/lich-5/commit/8237b109c79cbbe245a27ef65d77b19f4ee32967))
* **dr:** confirm a worn bucket flushed in dispose_trash, take an unflushed item back out ([#2312](https://github.com/elanthia-online/lich-5/issues/2312)) ([17bec3c](https://github.com/elanthia-online/lich-5/commit/17bec3c925f91f2de7988a31a8cf4dbe35b97bbf))
* **dr:** count a timed-out crafting GET only when a new item came into hand ([#2320](https://github.com/elanthia-online/lich-5/issues/2320)) ([2b9a7b4](https://github.com/elanthia-online/lich-5/commit/2b9a7b403d446afcfe2cfa2093ba0a925d9f6623))
* **dr:** count an instructions study as done only on the study's own line ([#2321](https://github.com/elanthia-online/lich-5/issues/2321)) ([f939b68](https://github.com/elanthia-online/lich-5/commit/f939b687b3a53fd26f50bd8f88f039055457437e))
* **dr:** never GET a crafting item by an id DRCI threw away, or out of a worn trash can ([#2313](https://github.com/elanthia-online/lich-5/issues/2313)) ([a1ed8e4](https://github.com/elanthia-online/lich-5/commit/a1ed8e48c4ead293fbe39ac60250fc97ed37de48))

## [5.24.1](https://github.com/elanthia-online/lich-5/compare/v5.24.0...v5.24.1) (2026-11-10)


### Bug Fixes

* **all:** check the gem home is writable before a gem repair ([#2306](https://github.com/elanthia-online/lich-5/issues/2306)) ([f6f83be](https://github.com/elanthia-online/lich-5/commit/f6f83be9a8a399a99f6d5c1686f8764c130553b1))
* **all:** retry the Windows snapshot rename Ruby reports as EXDEV ([#2305](https://github.com/elanthia-online/lich-5/issues/2305)) ([3895a62](https://github.com/elanthia-online/lich-5/commit/3895a62fbca3ad98907984d3f44fdd3a77ff3d81))
* **all:** wait on the Lich process handle before native gem replacement ([#2302](https://github.com/elanthia-online/lich-5/issues/2302)) ([7e359b8](https://github.com/elanthia-online/lich-5/commit/7e359b81b6611a101ad36e3a8b8fcb3258c9834f))

## [5.24.0](https://github.com/elanthia-online/lich-5/compare/v5.23.0...v5.24.0) (2026-11-09)


### Features

* **all:** running-script list for front ends (script_list feed, ;display scriptwindow) ([#2283](https://github.com/elanthia-online/lich-5/issues/2283)) ([ad96e69](https://github.com/elanthia-online/lich-5/commit/ad96e69af846f708645a05b113252e4c140e1404))
* **dr:** add DRCC.study_instructions ([#2246](https://github.com/elanthia-online/lich-5/issues/2246)) ([b8760bc](https://github.com/elanthia-online/lich-5/commit/b8760bc5c1352640edec48833a8214ec583829dd))
* **dr:** DRCC get/stow/check_consumables act by held id ([#2260](https://github.com/elanthia-online/lich-5/issues/2260)) ([d34db48](https://github.com/elanthia-online/lich-5/commit/d34db48e22fc8a64f4e601a78de7d3cd7f6622dd))
* **dr:** DRCC gets crafting items by remembered or feed ids ([#2261](https://github.com/elanthia-online/lich-5/issues/2261)) ([9d762cb](https://github.com/elanthia-online/lich-5/commit/9d762cb216f8f8446b14470fb2c4ac5bf8f7805c))
* **dr:** DRCI.held_ids, held_id, id_into_hand, worn_ref ([#2257](https://github.com/elanthia-online/lich-5/issues/2257)) ([9ea53b5](https://github.com/elanthia-online/lich-5/commit/9ea53b5c24fc5faa428c63d6e7382092f5dc3f90))
* **dr:** DRCI.put_away_item_result ([#2258](https://github.com/elanthia-online/lich-5/issues/2258)) ([bd2677a](https://github.com/elanthia-online/lich-5/commit/bd2677ad911ac07d2c094a8e14afb235d3d54169))
* **dr:** DRCT.order_item_result ([#2259](https://github.com/elanthia-online/lich-5/issues/2259)) ([ea38763](https://github.com/elanthia-online/lich-5/commit/ea38763304ad4b1caa774161e384225a97c293a1))


### Bug Fixes

* **all:** detect Saga installs on Windows, Linux, and macOS ([#2252](https://github.com/elanthia-online/lich-5/issues/2252)) ([4db8b09](https://github.com/elanthia-online/lich-5/commit/4db8b092c070e1714461844ef3b0348813036c2c))
* **all:** end GemCheck timeout children with KILL on Windows ([#2263](https://github.com/elanthia-online/lich-5/issues/2263)) ([58257bf](https://github.com/elanthia-online/lich-5/commit/58257bf1ccef908ec8f676905fba2084b7394167))
* **all:** enforce accepted Windows gem versions before startup ([#2128](https://github.com/elanthia-online/lich-5/issues/2128)) ([5f9f3c1](https://github.com/elanthia-online/lich-5/commit/5f9f3c1400f1212b815e4ac2f96f644d19851078))
* **all:** follow the promoted detachable client's PID in Frontend.pid ([#2098](https://github.com/elanthia-online/lich-5/issues/2098)) ([274ff78](https://github.com/elanthia-online/lich-5/commit/274ff78cbd0fdd1bd42f3fc2125ff4cff2e5c4dd))
* **all:** gate Windows releases on the shared R4L5 contract ([#2127](https://github.com/elanthia-online/lich-5/issues/2127)) ([67c534d](https://github.com/elanthia-online/lich-5/commit/67c534d4d1fe1a9e10286f54372c60cae637da45))
* **all:** GitHubClient sets open and read timeouts ([#2281](https://github.com/elanthia-online/lich-5/issues/2281)) ([d38c479](https://github.com/elanthia-online/lich-5/commit/d38c47962f1422ca0bfd3d5261bbb220c24f507f))
* **all:** lich5-update --track checks the DR Scripts file list, not scripts/ ([#2264](https://github.com/elanthia-online/lich-5/issues/2264)) ([a9b4b48](https://github.com/elanthia-online/lich-5/commit/a9b4b48dc3ee9e9b2481edbe6d840a00403188fa))
* **all:** lich5-update --track refuses a script the repo does not contain ([#2266](https://github.com/elanthia-online/lich-5/issues/2266)) ([41ac0a2](https://github.com/elanthia-online/lich-5/commit/41ac0a2c3d8e1422df3d5bf6171ded05e273b99a))
* **all:** lich5-update open-uri paths use GitHubClient timeouts ([#2284](https://github.com/elanthia-online/lich-5/issues/2284)) ([b9c1667](https://github.com/elanthia-online/lich-5/commit/b9c1667874959e3b1443bb2943aa70c6833170fd))
* **all:** lich5-update refuses tracks that never install and cleans up their leftovers ([#2265](https://github.com/elanthia-online/lich-5/issues/2265)) ([9d5032f](https://github.com/elanthia-online/lich-5/commit/9d5032f7f088d46a6fa8138af571f87132f2ff2b))
* **all:** lich5-update sync reports tracked scripts the repo does not contain ([#2280](https://github.com/elanthia-online/lich-5/issues/2280)) ([626bd84](https://github.com/elanthia-online/lich-5/commit/626bd8464c1d276da6f406170515d80dc03b8c08))
* **all:** PipeIO waits for input before reading so Windows spawns don't freeze --pipe ([#2289](https://github.com/elanthia-online/lich-5/issues/2289)) ([879b143](https://github.com/elanthia-online/lich-5/commit/879b143a65a71838d28a0a8d28703744ad8deb54))
* **all:** read the PID a detachable client sends with SET_FRONTEND_PID ([#2094](https://github.com/elanthia-online/lich-5/issues/2094)) ([37136c9](https://github.com/elanthia-online/lich-5/commit/37136c933aadc145e608d966f355192de8aa25e9))
* **all:** stop the shared Settings data_version connection from deadlocking Lich on Windows ([#2268](https://github.com/elanthia-online/lich-5/issues/2268)) ([173daa0](https://github.com/elanthia-online/lich-5/commit/173daa0ddc3d47ef71eb41849dc802bb0470a5bf))
* **dr:** check the live title before trusting a recycled instance UID ([#2184](https://github.com/elanthia-online/lich-5/issues/2184)) ([af0735b](https://github.com/elanthia-online/lich-5/commit/af0735bab0a49872e7b110354e6c6e3d82e5b45d))
* **dr:** DRCC.get_crafting_item stops on "You need a free hand" ([#2186](https://github.com/elanthia-online/lich-5/issues/2186)) ([321be03](https://github.com/elanthia-online/lich-5/commit/321be037c8cde20bef461da86bb460d3d914ffcb))
* **dr:** DRCC.stow_crafting_item and check_consumables report real failures ([#2256](https://github.com/elanthia-online/lich-5/issues/2256)) ([c727a40](https://github.com/elanthia-online/lich-5/commit/c727a403684e59bc086fe7a1eca40e49dc587719))
* **dr:** DRCC.stow_crafting_item stows a tool that won't fit the bag ([#2245](https://github.com/elanthia-online/lich-5/issues/2245)) ([bae103f](https://github.com/elanthia-online/lich-5/commit/bae103f5ac19c5feaef038d4b7ead7fad2c0c6d8))
* **dr:** DRCC.study_instructions ignores a quoted study-again prompt ([#2250](https://github.com/elanthia-online/lich-5/issues/2250)) ([d00d0b1](https://github.com/elanthia-online/lich-5/commit/d00d0b1c876468b0e72f2eb1ae6aba61bb926fbc))
* **dr:** DRCI.lift? matches "You need a free hand" ([#2215](https://github.com/elanthia-online/lich-5/issues/2215)) ([418464e](https://github.com/elanthia-online/lich-5/commit/418464eefe7883d4c02e8ab8dd0c6066f09d41c2))
* **dr:** DRCI.wearing? and exists? answer worn and held items without a TAP ([#2294](https://github.com/elanthia-online/lich-5/issues/2294)) ([403a934](https://github.com/elanthia-online/lich-5/commit/403a9346b3ae956913f4332a090ff0e44ee32b10))
* **dr:** DRCI.worn_ref matches worn names by the wearing?/exists? rule ([#2296](https://github.com/elanthia-online/lich-5/issues/2296)) ([5de48c4](https://github.com/elanthia-online/lich-5/commit/5de48c4662bb953f03473fa2723487f9f24e19f2))
* **dr:** DRCT.order_item treats a hands-full refusal as a failed order ([#2255](https://github.com/elanthia-online/lich-5/issues/2255)) ([4d6ed51](https://github.com/elanthia-online/lich-5/commit/4d6ed51fae286efbaeb35f607281012b0ab07cbb))
* **dr:** INV LIST and INV SEARCH leave the worn list to the worn-items stream ([#2293](https://github.com/elanthia-online/lich-5/issues/2293)) ([23e37d6](https://github.com/elanthia-online/lich-5/commit/23e37d6fb46913660f6696e4b36431f89c6729ab))
* **dr:** name a worn-out consumable by its hand noun, not its last word ([#2298](https://github.com/elanthia-online/lich-5/issues/2298)) ([6d31ae5](https://github.com/elanthia-online/lich-5/commit/6d31ae5b21e481a64d964f5fb2530d4bc18d4e85))
* **dr:** only let the game's own bank lines change DRBanking balances ([#2096](https://github.com/elanthia-online/lich-5/issues/2096)) ([fea28ef](https://github.com/elanthia-online/lich-5/commit/fea28ef7ce366b35a050c3ea0917b7ad1c94e376))
* **dr:** read the full room listing when the room objs component is cut short ([#2287](https://github.com/elanthia-online/lich-5/issues/2287)) ([20c9acf](https://github.com/elanthia-online/lich-5/commit/20c9acfc2579bf56222b94701ac70a19becf531d))
* **dr:** read the noun before "for a", "comprised of" and like flavor in get_noun ([#2299](https://github.com/elanthia-online/lich-5/issues/2299)) ([1ffb90a](https://github.com/elanthia-online/lich-5/commit/1ffb90a1c97e39ebf933801d90cd402eeef0f265))
* **dr:** refresh DR stats and skills when the character comes back to life ([#2097](https://github.com/elanthia-online/lich-5/issues/2097)) ([ad66122](https://github.com/elanthia-online/lich-5/commit/ad66122ca71c99bda5af4ffeb607055e45918492))
* **dr:** register the genie front end with the streams capability ([#2300](https://github.com/elanthia-online/lich-5/issues/2300)) ([48217fa](https://github.com/elanthia-online/lich-5/commit/48217fa0f23769550bd7092b6820b94d49a4240d))
* **dr:** take the held_id name's noun from DRC.get_noun ([#2297](https://github.com/elanthia-online/lich-5/issues/2297)) ([f464b50](https://github.com/elanthia-online/lich-5/commit/f464b50ce16c8495f2686a8525dc89e0a93231e1))
* **dr:** treat a SlackBot token check Slack could not answer as no answer ([#2095](https://github.com/elanthia-online/lich-5/issues/2095)) ([89fa0fd](https://github.com/elanthia-online/lich-5/commit/89fa0fd77758e6d4c4385c6194dbc65535e47a3d))
* **gs:** add new Artificer, Arcane Archer and Voln Avenger ascension abilities ([#2291](https://github.com/elanthia-online/lich-5/issues/2291)) ([cc45ed7](https://github.com/elanthia-online/lich-5/commit/cc45ed702dc31af5c9b8efc455f9e4744fdbc2fa))
* **gs:** detect Voln Symbol of Sleep reveals in Overwatch ([#2253](https://github.com/elanthia-online/lich-5/issues/2253)) ([a12caea](https://github.com/elanthia-online/lich-5/commit/a12caea8d1f26793f7d27720a84141afe117746c))
* **gs:** keep a busy infomon.db from freezing Lich or leaking the DB lock ([#2247](https://github.com/elanthia-online/lich-5/issues/2247)) ([af57c76](https://github.com/elanthia-online/lich-5/commit/af57c763fa127d26d13a6f8fab70868442b04d6e))
* **gs:** resolve effect names by id when ;magic sees duplicate names ([#2249](https://github.com/elanthia-online/lich-5/issues/2249)) ([6841bb2](https://github.com/elanthia-online/lich-5/commit/6841bb2879b9a32792365248c7a98133a120afb1))
* **gs:** stash_hands stops dragging once the item has left the hand ([#2286](https://github.com/elanthia-online/lich-5/issues/2286)) ([adebeef](https://github.com/elanthia-online/lich-5/commit/adebeef0c98ee4c88964e95917be3ded85f10157))
* **gs:** stop PROFILE of another player from overwriting CHE ([#2301](https://github.com/elanthia-online/lich-5/issues/2301)) ([721e218](https://github.com/elanthia-online/lich-5/commit/721e218fcf2e4d2595bcb2c63db0b98ecdad4240))

## [5.23.0](https://github.com/elanthia-online/lich-5/compare/v5.22.0...v5.23.0) (2026-10-27)


### Features

* **all:** count the first leg in Map.estimate_time with a from: room ([#1739](https://github.com/elanthia-online/lich-5/issues/1739)) ([e230ef2](https://github.com/elanthia-online/lich-5/commit/e230ef23a7684285415062fbf74cbe52343f0e84))
* **all:** let each client declare the rich-stream rewrites it handles ([#1726](https://github.com/elanthia-online/lich-5/issues/1726)) ([afab365](https://github.com/elanthia-online/lich-5/commit/afab365b780776d754ad51ac414ecc87e3d73daf))
* **all:** log the intercepted and emitted client strings ([#1731](https://github.com/elanthia-online/lich-5/issues/1731)) ([db7ffae](https://github.com/elanthia-online/lich-5/commit/db7ffae985fca5fbccb4c741f5ce97ca61caff74))
* **all:** parse the Saga &lt;room&gt; element natively ([#1707](https://github.com/elanthia-online/lich-5/issues/1707)) ([e907362](https://github.com/elanthia-online/lich-5/commit/e907362a73fa2e6da0a5c6a40b3fe804c86c3ae4))
* **all:** replace a proxied front end's client string with Lich's ([#1724](https://github.com/elanthia-online/lich-5/issues/1724)) ([7d567b5](https://github.com/elanthia-online/lich-5/commit/7d567b522824c8f842357d0af87cf7e1c6204dcd))
* **all:** rewrite &lt;room&gt; to the legacy layout for front ends without room_element ([#1708](https://github.com/elanthia-online/lich-5/issues/1708)) ([6331e46](https://github.com/elanthia-online/lich-5/commit/6331e46771be8d4b354b9fcf170e44b0949b9dad))
* **all:** Saga identifies as /P:SAGA in the headless handshake; add --fe-version ([#1682](https://github.com/elanthia-online/lich-5/issues/1682)) ([7184407](https://github.com/elanthia-online/lich-5/commit/7184407d3cbdcd6e9b2a659e7e29ccece0eb4c4f))
* **all:** skip syncing eo/scripts scripts that need a newer Lich ([#1692](https://github.com/elanthia-online/lich-5/issues/1692)) ([f4cc3e3](https://github.com/elanthia-online/lich-5/commit/f4cc3e33e316fdf797ad573a71c0f1ccf205e0d8))
* **dr:** DRCA.day_night_ok? exposes the waggle day/night rule ([#1691](https://github.com/elanthia-online/lich-5/issues/1691)) ([dd31c16](https://github.com/elanthia-online/lich-5/commit/dd31c164735b9aa69dabbe5bee145f6896846841))
* **dr:** ignore NPCs by full name as well as noun ([#1817](https://github.com/elanthia-online/lich-5/issues/1817)) ([56369a5](https://github.com/elanthia-online/lich-5/commit/56369a541fb6a6202b8b23927857630706461f0a))
* **dr:** opt-in filter for the room description DragonRealms sends with FLAG DESCRIPTION OFF ([#1725](https://github.com/elanthia-online/lich-5/issues/1725)) ([50c68c9](https://github.com/elanthia-online/lich-5/commit/50c68c9f8c2b76d0ed3e3846240855bc3be73fd3))
* **dr:** send the legacy compass after a &lt;room&gt; block rewritten for the front end ([#1721](https://github.com/elanthia-online/lich-5/issues/1721)) ([34f77eb](https://github.com/elanthia-online/lich-5/commit/34f77eb2277c4849cfa15a2b4ecbcd48168e2be8))
* **dr:** strip game links and doubled bold for front ends without them ([#1722](https://github.com/elanthia-online/lich-5/issues/1722)) ([123c9a3](https://github.com/elanthia-online/lich-5/commit/123c9a325cdf3771b4f950be06f3f69bc1df005b))


### Bug Fixes

* **all:** --frontend=saga headless detachable clients get Saga handling ([#1696](https://github.com/elanthia-online/lich-5/issues/1696)) ([50d13f2](https://github.com/elanthia-online/lich-5/commit/50d13f2337dbb340f468482dd33ba5a1c275822b))
* **all:** --login no longer rejects transport/bind options as game codes ([#1685](https://github.com/elanthia-online/lich-5/issues/1685)) ([fc03e4d](https://github.com/elanthia-online/lich-5/commit/fc03e4d3a1b778700e61695f577ab7a1986503cb))
* **all:** ;hmr no longer reloads gem/stdlib files or dies on SyntaxError ([#1718](https://github.com/elanthia-online/lich-5/issues/1718)) ([3d905b1](https://github.com/elanthia-online/lich-5/commit/3d905b15e5109d483e572adae55ca902206eb32d))
* **all:** bound set retries when the database remains busy ([#1776](https://github.com/elanthia-online/lich-5/issues/1776)) ([54a637f](https://github.com/elanthia-online/lich-5/commit/54a637fc2de1b8061d6fea4d3109bf3640754b9b))
* **all:** close the frontend settings temp file before renaming it, and retry sharing violations ([#1808](https://github.com/elanthia-online/lich-5/issues/1808)) ([38e1646](https://github.com/elanthia-online/lich-5/commit/38e1646f9c0cc68caed51339929f789677d9cdb3))
* **all:** confirm a beta install with a second command instead of reading the client socket ([#1737](https://github.com/elanthia-online/lich-5/issues/1737)) ([9915523](https://github.com/elanthia-online/lich-5/commit/991552346cb16c4be5d3aa125e435ae77db0df12))
* **all:** coordinate active-session handler lifetime ([#1777](https://github.com/elanthia-online/lich-5/issues/1777)) ([e1bb7b8](https://github.com/elanthia-online/lich-5/commit/e1bb7b83a50efd6ac71547107524ffdebcc9eb46))
* **all:** explain a missing .sal launch file instead of crashing ([#1818](https://github.com/elanthia-online/lich-5/issues/1818)) ([7e5ea32](https://github.com/elanthia-online/lich-5/commit/7e5ea32830cd499f09a4be777c7bab65b1bd7318))
* **all:** fail unreadable scripts without caching libraries ([#1778](https://github.com/elanthia-online/lich-5/issues/1778)) ([14faaf4](https://github.com/elanthia-online/lich-5/commit/14faaf4a10d43656617f5b8cc48337ace1b2f130))
* **all:** guard ActiveSpell and Gift references in XMLParser ([#1711](https://github.com/elanthia-online/lich-5/issues/1711)) ([1d720e1](https://github.com/elanthia-online/lich-5/commit/1d720e1d70d89c37834549616dbb89ae17c0be57))
* **all:** hold the revert lock while snapshotting and refuse cut-off older snapshots ([#1810](https://github.com/elanthia-online/lich-5/issues/1810)) ([6b20068](https://github.com/elanthia-online/lich-5/commit/6b20068bad04e73ea51136931919ac25680afa07))
* **all:** keep the existing map when Map.save_json fails ([#1751](https://github.com/elanthia-online/lich-5/issues/1751)) ([c4ffe33](https://github.com/elanthia-online/lich-5/commit/c4ffe33635aea2326c2a11a9a7755ab616663d8e))
* **all:** keep Vars dirty when a save fails so it is retried ([#1763](https://github.com/elanthia-online/lich-5/issues/1763)) ([4cdd9cf](https://github.com/elanthia-online/lich-5/commit/4cdd9cf123566855acbf9093020af46af7dc1007))
* **all:** let SQLite lock waits release the GVL on every connection ([#1771](https://github.com/elanthia-online/lich-5/issues/1771)) ([ac37280](https://github.com/elanthia-online/lich-5/commit/ac37280f6b63573dcb7ce60103eae2649b4959f2))
* **all:** make a Settings write under a navigation path a key-level compare-and-swap ([#1807](https://github.com/elanthia-online/lich-5/issues/1807)) ([725c5a6](https://github.com/elanthia-online/lich-5/commit/725c5a6f6ed9209e5351333ca40f404b29d3da87))
* **all:** make SQLite3::Backup on lich.db3 connections safe to interrupt and share ([#1812](https://github.com/elanthia-online/lich-5/issues/1812)) ([bdd8a5c](https://github.com/elanthia-online/lich-5/commit/bdd8a5c6f77515b88de86d569bdb8b5de27f8b2b))
* **all:** normalize character names one way across entry.yaml writes and lookups ([#1821](https://github.com/elanthia-online/lich-5/issues/1821)) ([1d90a2d](https://github.com/elanthia-online/lich-5/commit/1d90a2d08b5bc0e2f26ea858d4fca4415802b6cc))
* **all:** note Lich's client string on the Wizard and Frostbite paths ([#1733](https://github.com/elanthia-online/lich-5/issues/1733)) ([612d91d](https://github.com/elanthia-online/lich-5/commit/612d91d680e3f304264a74699e9d5c9968cc48bc))
* **all:** persist display settings before applying changes ([#1779](https://github.com/elanthia-online/lich-5/issues/1779)) ([c79d677](https://github.com/elanthia-online/lich-5/commit/c79d677d7064a4aa766b1c7a21497244a8823dde))
* **all:** preserve native dependency recovery rollback state (F63) ([#1781](https://github.com/elanthia-online/lich-5/issues/1781)) ([2746ff3](https://github.com/elanthia-online/lich-5/commit/2746ff3389b2a49ed3032896839825ceb75b946c))
* **all:** protect credential publication and CLI account updates (F1) ([#1782](https://github.com/elanthia-online/lich-5/issues/1782)) ([b3a503a](https://github.com/elanthia-online/lich-5/commit/b3a503ae8cc9a7cb78819a2c765e7cfd68f17334))
* **all:** re-check GitHub on every lich5-update --update instead of reusing a stale target ([#1806](https://github.com/elanthia-online/lich-5/issues/1806)) ([873fe66](https://github.com/elanthia-online/lich-5/commit/873fe668b46a6312e9c0cb9b0f41a521862dbf51))
* **all:** recommend Ruby 4.0.9 for security fixes and refresh Gemfile.lock ([#1825](https://github.com/elanthia-online/lich-5/issues/1825)) ([536a373](https://github.com/elanthia-online/lich-5/commit/536a373f63351837986ce026e59d5802b0cbe476))
* **all:** recover session heartbeats after transient failures ([#1775](https://github.com/elanthia-online/lich-5/issues/1775)) ([6b9896b](https://github.com/elanthia-online/lich-5/commit/6b9896ba5a8f3fa7d5bf2116ac79b25397801303))
* **all:** remove broken Win32 shellexecute path, fix Windows error paths ([#1822](https://github.com/elanthia-online/lich-5/issues/1822)) ([10219f2](https://github.com/elanthia-online/lich-5/commit/10219f21bc2b5d8478fcadca0f2c0b4e9e5bd162))
* **all:** repair nested quotes before judging a stream desync ([#1732](https://github.com/elanthia-online/lich-5/issues/1732)) ([91fac90](https://github.com/elanthia-online/lich-5/commit/91fac90bae43e0ad580c704dafdcb4302c68ed2d))
* **all:** replace updated files atomically without moving them away ([#1754](https://github.com/elanthia-online/lich-5/issues/1754)) ([78353d4](https://github.com/elanthia-online/lich-5/commit/78353d4ffd9e36e2d439a67bf0f26c00e13fa384))
* **all:** replay Settings proxy writes on the stored row, keeping other sessions' entries ([#1772](https://github.com/elanthia-online/lich-5/issues/1772)) ([d08d212](https://github.com/elanthia-online/lich-5/commit/d08d212ff5ec9394cfd8f1155679782c88ceb9e3))
* **all:** respond, _respond and Lich::Messaging.msg return nil again ([#1801](https://github.com/elanthia-online/lich-5/issues/1801)) ([e6ff929](https://github.com/elanthia-online/lich-5/commit/e6ff929f13a94f255d2c59eefd51fbba33b4d12c))
* **all:** send Wrayth 1.0.1.28 client string for server XML feed ([#1858](https://github.com/elanthia-online/lich-5/issues/1858)) ([4705150](https://github.com/elanthia-online/lich-5/commit/4705150afc97446d6bc0b70f0d2683923f2432f1))
* **all:** serialize the map without moving rooms off their ids ([#1797](https://github.com/elanthia-online/lich-5/issues/1797)) ([501bbc4](https://github.com/elanthia-online/lich-5/commit/501bbc40c70e9650ca0d991e426b9df83ec69c57))
* **all:** share one end-anchored roundtime wait pattern across fput, dothis and move ([#1767](https://github.com/elanthia-online/lich-5/issues/1767)) ([779eed0](https://github.com/elanthia-online/lich-5/commit/779eed0e99460aeb3b99dec76a40e3d0fe13d909))
* **all:** show other sessions' Settings changes on the next read ([#1769](https://github.com/elanthia-online/lich-5/issues/1769)) ([3e0e1a2](https://github.com/elanthia-online/lich-5/commit/3e0e1a20bc0085377d36fa25ea1aed9f94dedfb5))
* **all:** stage lich5-update snapshots and refuse to revert from an incomplete one ([#1755](https://github.com/elanthia-online/lich-5/issues/1755)) ([149a448](https://github.com/elanthia-online/lich-5/commit/149a4481800227be667f3361282d0cc4ec9d9bd9))
* **all:** store writes made through Settings iteration and derived views ([#1787](https://github.com/elanthia-online/lich-5/issues/1787)) ([7a6ab59](https://github.com/elanthia-online/lich-5/commit/7a6ab597a6aded030b0afee04347f86e5ad989ea))
* **all:** TextStripper.strip raises ArgumentError for invalid modes as documented ([#1762](https://github.com/elanthia-online/lich-5/issues/1762)) ([181938e](https://github.com/elanthia-online/lich-5/commit/181938e88dbec272a90fab07e631dbbba6ed3e92))
* **all:** trim whitespace from GameObj nouns ([#1730](https://github.com/elanthia-online/lich-5/issues/1730)) ([a326122](https://github.com/elanthia-online/lich-5/commit/a326122716329498d6e6eef24be0129ac55f2f31))
* **all:** validate --add-account arguments and correct frontend note ([#1820](https://github.com/elanthia-online/lich-5/issues/1820)) ([4026189](https://github.com/elanthia-online/lich-5/commit/4026189608badb29983430b4089c97b86b257b40))
* **all:** write personal map targets into go2's custom targets ([#1800](https://github.com/elanthia-online/lich-5/issues/1800)) ([2f05b53](https://github.com/elanthia-online/lich-5/commit/2f05b531f717a3df501ee18b4ec8f9d39c315d84))
* **all:** write top-level Settings keys into the current row with a compare-and-swap ([#1742](https://github.com/elanthia-online/lich-5/issues/1742)) ([abf63cf](https://github.com/elanthia-online/lich-5/commit/abf63cfd816ba0f4e489dc5d73435270db607c3f))
* **dr:** alert when a held gear-set item fails to wear or put away ([#1757](https://github.com/elanthia-online/lich-5/issues/1757)) ([70b9a6a](https://github.com/elanthia-online/lich-5/commit/70b9a6ae5f78c6df58b5b88fde66bcb4272e02fa))
* **dr:** anchor DRParser state patterns against player speech and ESP ([#1827](https://github.com/elanthia-online/lich-5/issues/1827)) ([dfc3ca8](https://github.com/elanthia-online/lich-5/commit/dfc3ca86a8146c12fd917d39aee9539e6b974b94))
* **dr:** bound check_moonwatch's wait and wait for real moon data ([#1759](https://github.com/elanthia-online/lich-5/issues/1759)) ([bc1b134](https://github.com/elanthia-online/lich-5/commit/bc1b134d791172be964c9602714a020ffb9d2f1c))
* **dr:** bound DRC.collect retries in a room that stays cluttered ([#1791](https://github.com/elanthia-online/lich-5/issues/1791)) ([26bc075](https://github.com/elanthia-online/lich-5/commit/26bc075027b511128f59187d2bbf18eb015fab2a))
* **dr:** bound SlackBot token request wait on a quiet stream ([#1741](https://github.com/elanthia-online/lich-5/issues/1741)) ([247b5fe](https://github.com/elanthia-online/lich-5/commit/247b5fec18199e4458343f6266660adfd0738f32))
* **dr:** cap each Slack call SlackBot.new makes at startup ([#1811](https://github.com/elanthia-online/lich-5/issues/1811)) ([1e07af6](https://github.com/elanthia-online/lich-5/commit/1e07af66aa4a69361fc9455accf3c18a5e757d89))
* **dr:** don't charge or cast after a prep that drew no reply and shows no spell ([#1804](https://github.com/elanthia-online/lich-5/issues/1804)) ([a16abba](https://github.com/elanthia-online/lich-5/commit/a16abbadf476cd3decad52213dfd254b64334810))
* **dr:** DRC.bput resends once per roundtime refusal and ignores player speech ([#1693](https://github.com/elanthia-online/lich-5/issues/1693)) ([d451055](https://github.com/elanthia-online/lich-5/commit/d451055df83c7d0e1a7a369a176f24a02e079697))
* **dr:** DRC.bput returns the immobile reply to callers that list it ([#1758](https://github.com/elanthia-online/lich-5/issues/1758)) ([3135416](https://github.com/elanthia-online/lich-5/commit/31354169041cf0112f6854df6306ed52d6de90ee))
* **dr:** DRC.retreat stops when held or unable to stand ([#1805](https://github.com/elanthia-online/lich-5/issues/1805)) ([509ee3a](https://github.com/elanthia-online/lich-5/commit/509ee3aee5e2c5d1b528b01402eaf8bc49a6d29e))
* **dr:** DRCC.empty_crucible? tilts molten metal and stops after 3 passes ([#1756](https://github.com/elanthia-online/lich-5/issues/1756)) ([bed48a4](https://github.com/elanthia-online/lich-5/commit/bed48a44e36fe23428617886bd074bf50f1ba40b))
* **dr:** DRCC.get_crafting_item stops on "can't quite lift it" and keeps skip_exit ([#1750](https://github.com/elanthia-online/lich-5/issues/1750)) ([0939303](https://github.com/elanthia-online/lich-5/commit/0939303ec85de1801062f9b3096cad703c7f60b4))
* **dr:** DRCC.repair_own_tools stows the tool once and stops on engaged ([#1802](https://github.com/elanthia-online/lich-5/issues/1802)) ([229f848](https://github.com/elanthia-online/lich-5/commit/229f848176c0db23cc3ca3c2be11d719bdb508d2))
* **dr:** DRCC.stow_crafting_item stops retrying a belt tie that can't succeed ([#1752](https://github.com/elanthia-online/lich-5/issues/1752)) ([b59b12b](https://github.com/elanthia-online/lich-5/commit/b59b12bc31f96c438ced8520db0518c36052abd5))
* **dr:** DRCI tie success reply must start with the TIE verb ([#1790](https://github.com/elanthia-online/lich-5/issues/1790)) ([4312742](https://github.com/elanthia-online/lich-5/commit/431274209ebe7608fec537b1e43d876942fb3210))
* **dr:** DRCI.dispose_trash never re-fetches an item it already held ([#1793](https://github.com/elanthia-online/lich-5/issues/1793)) ([4e9c37d](https://github.com/elanthia-online/lich-5/commit/4e9c37d486728c210ee08bba6f25fbc37484ec92))
* **dr:** DRCMM.set_planet_data returns nil when no planet can be used ([#1735](https://github.com/elanthia-online/lich-5/issues/1735)) ([56af076](https://github.com/elanthia-online/lich-5/commit/56af0767c48e7f82d180f3e1d3ffa29bcb3f545a))
* **dr:** DRCT merchant helpers stop when the walk to the shop fails ([#1803](https://github.com/elanthia-online/lich-5/issues/1803)) ([fd5adca](https://github.com/elanthia-online/lich-5/commit/fd5adca3d068f24d2a9b5784c3b58745e6c01b01))
* **dr:** DRCT.find_empty_room asks the predicate in the buddy pass ([#1815](https://github.com/elanthia-online/lich-5/issues/1815)) ([22d0891](https://github.com/elanthia-online/lich-5/commit/22d08918f5b7d38e79d1f6ae173b16284aa4656b))
* **dr:** DRCT.find_empty_room falls back at once when the last buddy room is unreachable ([#1760](https://github.com/elanthia-online/lich-5/issues/1760)) ([1a362cf](https://github.com/elanthia-online/lich-5/commit/1a362cfc1d3f649274b8b9c20e9cee2603f333b9))
* **dr:** DRCT.find_empty_room skips a room walk_to can't reach ([#1736](https://github.com/elanthia-online/lich-5/issues/1736)) ([f75b413](https://github.com/elanthia-online/lich-5/commit/f75b41349c5af90c880f1929bd777e5509a44634))
* **dr:** DRCT.find_empty_room stops when it has no room it can reach ([#1794](https://github.com/elanthia-online/lich-5/issues/1794)) ([240013b](https://github.com/elanthia-online/lich-5/commit/240013bfa950fc2fc21dbb7dc7d0beb3b6072d12))
* **dr:** drop custom spell messages that can match zero characters ([#1795](https://github.com/elanthia-online/lich-5/issues/1795)) ([be9b4dc](https://github.com/elanthia-online/lich-5/commit/be9b4dc2661e1f58b0af9ad65cac07beebdec8a3))
* **dr:** enter the exp-columns branch only when the scan reads a column ([#1829](https://github.com/elanthia-online/lich-5/issues/1829)) ([d7ef2ef](https://github.com/elanthia-online/lich-5/commit/d7ef2ef7a84994f459b3198939c7818ac279212f))
* **dr:** identify a room without a usable UID by a unique text match ([#1788](https://github.com/elanthia-online/lich-5/issues/1788)) ([c45f747](https://github.com/elanthia-online/lich-5/commit/c45f7476adc48b7d53fde1fef78b9817686addb4))
* **dr:** keep DRBanking balances in per-character rows ([#1743](https://github.com/elanthia-online/lich-5/issues/1743)) ([3108a5a](https://github.com/elanthia-online/lich-5/commit/3108a5a5437ace0e420c3d8cce355350bca3dcf3))
* **dr:** keep DRC.collect practice mode on the cluttered-room retry ([#1747](https://github.com/elanthia-online/lich-5/issues/1747)) ([30d6974](https://github.com/elanthia-online/lich-5/commit/30d69748f443f141538bf85e4aa61a2b8d46aada))
* **dr:** keep one experience reporter through expgains off/on and hot reload ([#1738](https://github.com/elanthia-online/lich-5/issues/1738)) ([446b408](https://github.com/elanthia-online/lich-5/commit/446b40852efdbc16cea8e91c34ea44082f4521d5))
* **dr:** keep the SlackBot users cache per token ([#1796](https://github.com/elanthia-online/lich-5/issues/1796)) ([83ec95d](https://github.com/elanthia-online/lich-5/commit/83ec95dc968779209a19e83ad8961084100f21ab))
* **dr:** list duplicate room NPCs as plain nouns and make DRRoom.npcs read-only ([#1816](https://github.com/elanthia-online/lich-5/issues/1816)) ([4fd1643](https://github.com/elanthia-online/lich-5/commit/4fd16437a415b3357ca8db7801b87428662d48dc))
* **dr:** make the issue_command timeout guards fire and flag uncaptured health ([#1744](https://github.com/elanthia-online/lich-5/issues/1744)) ([eb286ef](https://github.com/elanthia-online/lich-5/commit/eb286efec006b394ba389b1ea31864a8d4663e61))
* **dr:** match DRParser patterns and Flags against a link-stripped line ([#1702](https://github.com/elanthia-online/lich-5/issues/1702)) ([6571109](https://github.com/elanthia-online/lich-5/commit/65711092efb480105476abaa12e7af6e71e0f108))
* **dr:** only mark SlackBot initialized after users.list succeeds ([#1748](https://github.com/elanthia-online/lich-5/issues/1748)) ([1949bff](https://github.com/elanthia-online/lich-5/commit/1949bff5424deade82a440e58d74051d75d04753))
* **dr:** parse the current Moon Mage PERC MANA reply in DRCA.perc_mana ([#1792](https://github.com/elanthia-online/lich-5/issues/1792)) ([adf6d39](https://github.com/elanthia-online/lich-5/commit/adf6d39462526dbd5e5da4e99bfb46138454dc77))
* **dr:** recipe_lookup returns the recipe picked from its menu ([#1746](https://github.com/elanthia-online/lich-5/issues/1746)) ([8c9a83c](https://github.com/elanthia-online/lich-5/commit/8c9a83cee476615704dfb2a948c80e617fc6d4d1))
* **dr:** rejoin lines cut by a roundtime refusal ([#1857](https://github.com/elanthia-online/lich-5/issues/1857)) ([c0ee8f7](https://github.com/elanthia-online/lich-5/commit/c0ee8f7b02333d65e60c56a0e0c03ef24f6758d8))
* **dr:** stage the worn inv stream and learn the stow container from its header ([#1709](https://github.com/elanthia-online/lich-5/issues/1709)) ([27f0a9c](https://github.com/elanthia-online/lich-5/commit/27f0a9c44f0ac15617c523ee90cddcdca4e4902f))
* **dr:** stop Flags.add from racing DRParser.check_events ([#1828](https://github.com/elanthia-online/lich-5/issues/1828)) ([7dba9ca](https://github.com/elanthia-online/lich-5/commit/7dba9ca584bd061ceb1a608443eed977af7281e1))
* **dr:** stop SlackBot connection failures from killing the calling script ([#1809](https://github.com/elanthia-online/lich-5/issues/1809)) ([4cb2db1](https://github.com/elanthia-online/lich-5/commit/4cb2db1c794bbf188f5e72a90353eff016998844))
* **dr:** use the GS link path for room objs/players when links are present ([#1705](https://github.com/elanthia-online/lich-5/issues/1705)) ([b5659e9](https://github.com/elanthia-online/lich-5/commit/b5659e9513917440844874cab4a418ecc8de2332))
* **dr:** walk_to fails loudly from an unresolved room and reports arrival by Room.current ([#1749](https://github.com/elanthia-online/lich-5/issues/1749)) ([a5f27a3](https://github.com/elanthia-online/lich-5/commit/a5f27a3605bacc9fe06e74998512897c8b632d24))
* **gs:** apply standalone crtrStatus updates to known creatures ([#1716](https://github.com/elanthia-online/lich-5/issues/1716)) ([6d8be3a](https://github.com/elanthia-online/lich-5/commit/6d8be3aacb34cd39e29b24d72e6b4a7d6f6611bd))
* **gs:** drop Creature.damage_report delegators to removed methods ([#1717](https://github.com/elanthia-online/lich-5/issues/1717)) ([366799b](https://github.com/elanthia-online/lich-5/commit/366799b490cf332b01b01064d4298955159d65eb))
* **gs:** guard the GemStone Creature.register call in XMLParser ([#1719](https://github.com/elanthia-online/lich-5/issues/1719)) ([387e7de](https://github.com/elanthia-online/lich-5/commit/387e7de13d53cba56620ddf925a5a9dc7b4ecf52))
* **gs:** let a failed Infomon write be retried ([#1765](https://github.com/elanthia-online/lich-5/issues/1765)) ([5f303e8](https://github.com/elanthia-online/lich-5/commit/5f303e82d8f5d4c1de8cf77ce6cc000c06c90b48))
* **gs:** match held ready-list items by exact id, not substring ([#1764](https://github.com/elanthia-online/lich-5/issues/1764)) ([a704a13](https://github.com/elanthia-online/lich-5/commit/a704a1305e75653d1f94a3721c85eb6693186ced))
* **gs:** recognize Council of Light Lodge joins ([#1773](https://github.com/elanthia-online/lich-5/issues/1773)) ([4b52fa8](https://github.com/elanthia-online/lich-5/commit/4b52fa8c3527a0f3d92ae38e19cdf916be63ce58))
* **gs:** release Infomon DB lock when a parsed section errors ([#1766](https://github.com/elanthia-online/lich-5/issues/1766)) ([42a4a2f](https://github.com/elanthia-online/lich-5/commit/42a4a2fda3c3ce9586689c45a0175a10441189d4))
* **gs:** restore non-corporeal neck critical location ([#1774](https://github.com/elanthia-online/lich-5/issues/1774)) ([ee26ffe](https://github.com/elanthia-online/lich-5/commit/ee26ffe67bc7d163d7bc39ec6e7984717bee4d80))


### Refactoring

* **all:** detect stream capabilities per session ([#1703](https://github.com/elanthia-online/lich-5/issues/1703)) ([e2386e2](https://github.com/elanthia-online/lich-5/commit/e2386e2a61a82b414ab729be22b5c8543dd5d195))
* **all:** drop the pre-5.12 launch-flag branch and pin its specs to exact flags ([#1745](https://github.com/elanthia-online/lich-5/issues/1745)) ([5abe561](https://github.com/elanthia-online/lich-5/commit/5abe56116f877a3e4aa481c00f36fa1fd8209462))
* **all:** game-specific XMLParser deltas, map-style (subtitle UID first) ([#1704](https://github.com/elanthia-online/lich-5/issues/1704)) ([e2e9892](https://github.com/elanthia-online/lich-5/commit/e2e9892fa1dd00f9b749b342c5bf7a0a27c33c8a))
* **all:** move identical combat/atmospherics tag handling into GameInstance::Base ([#1710](https://github.com/elanthia-online/lich-5/issues/1710)) ([fc1e788](https://github.com/elanthia-online/lich-5/commit/fc1e788cb3ff0ef291c6f2e644b4fa4bfa36fbe7))
* **all:** move the crtrStatus apply policy into the game deltas ([#1706](https://github.com/elanthia-online/lich-5/issues/1706)) ([a65cea2](https://github.com/elanthia-online/lich-5/commit/a65cea2145e2a9c90d79a515fac44f033de529b7))
* **all:** remove the deprecated LoginHelpers.lich_version_at_least? ([#1799](https://github.com/elanthia-online/lich-5/issues/1799)) ([8b12b9b](https://github.com/elanthia-online/lich-5/commit/8b12b9bb00fc63bfa843552a4f623322d03512c7))
* **all:** share the Creature facade via Lich::Common::CreatureFacade ([#1712](https://github.com/elanthia-online/lich-5/issues/1712)) ([6117765](https://github.com/elanthia-online/lich-5/commit/6117765b3057d57b19dc4173f22d1f5a098bd6d7))


### Documentation

* **all:** organize docs/ into subsystem folders with an index ([#1734](https://github.com/elanthia-online/lich-5/issues/1734)) ([295926a](https://github.com/elanthia-online/lich-5/commit/295926a789f8c043f7fde2dd47aa941e4f8fed93))
* **all:** record Saga-stream series decisions and unverified dr-scripts consumers ([#1713](https://github.com/elanthia-online/lich-5/issues/1713)) ([a11b0a6](https://github.com/elanthia-online/lich-5/commit/a11b0a6a3f898990f85d26ad24189d3c77688128))
* **dr:** document DRCA.prepare? and cast? results on a bput timeout ([#1740](https://github.com/elanthia-online/lich-5/issues/1740)) ([a51a340](https://github.com/elanthia-online/lich-5/commit/a51a340fc1ffc854cf41934fac80fd20578a9855))

## [5.22.0](https://github.com/elanthia-online/lich-5/compare/v5.21.0...v5.22.0) (2026-10-07)


### Features

* **all:** --pipe -g honours the frontend flag, and --sentinel requests the origin marker ([#1677](https://github.com/elanthia-online/lich-5/issues/1677)) ([58ffd5f](https://github.com/elanthia-online/lich-5/commit/58ffd5f19b609df0a22c9060f8ad72781a2bc559))
* **all:** add deterministic hook priorities ([#1621](https://github.com/elanthia-online/lich-5/issues/1621)) ([c3bd607](https://github.com/elanthia-online/lich-5/commit/c3bd607c95025d43e314d716f15aa8057587b8c8))
* **all:** add Events, a script-to-script notification primitive; combat emits on it ([#1619](https://github.com/elanthia-online/lich-5/issues/1619)) ([2e3438b](https://github.com/elanthia-online/lich-5/commit/2e3438b10089d1d609e231d288c53dd4ac4433e5))
* **all:** add opt-in bounded script execution guards ([#1575](https://github.com/elanthia-online/lich-5/issues/1575)) ([68854b5](https://github.com/elanthia-online/lich-5/commit/68854b5dee056a4954590e74e6e4dd9f7f025cc6))
* **all:** add static-only map route selection ([#1577](https://github.com/elanthia-online/lich-5/issues/1577)) ([6ef113d](https://github.com/elanthia-online/lich-5/commit/6ef113d5a9bd783f005a74f4ee4aa31bbae2f32c))
* **all:** bounded fput with max_resends, interrupt, resend_transient and failure symbols ([#1587](https://github.com/elanthia-online/lich-5/issues/1587)) ([ce942c0](https://github.com/elanthia-online/lich-5/commit/ce942c0d297de92ab8dd26c8e6c39a79c7f41620))
* **all:** Map.boundary_rooms_for(ids), the perimeter of any set of rooms ([#1660](https://github.com/elanthia-online/lich-5/issues/1660)) ([19bf243](https://github.com/elanthia-online/lich-5/commit/19bf24336d56f4517b7c00bbab13dfe279ea97e8))
* **all:** Spell.results_regex, the lines cast waits on, exposed ([#1590](https://github.com/elanthia-online/lich-5/issues/1590)) ([4428629](https://github.com/elanthia-online/lich-5/commit/442862907a7d3c16c2fee4e7b0ab022ad379c9d4))
* **all:** sticky ever_hostile? keeps Sympathy'd creatures in targets ([#1665](https://github.com/elanthia-online/lich-5/issues/1665)) ([e31a642](https://github.com/elanthia-online/lich-5/commit/e31a642eec112eebcd3e6f83d0be692b6057ae8e))
* **gs:** add trustworthy combat observation provenance ([#1576](https://github.com/elanthia-online/lich-5/issues/1576)) ([5e335b9](https://github.com/elanthia-online/lich-5/commit/5e335b91d76600c145121608757aac9d537d0863))
* **gs:** combat definition supplements from a player YAML file ([#1607](https://github.com/elanthia-online/lich-5/issues/1607)) ([096e66d](https://github.com/elanthia-online/lich-5/commit/096e66d40c924cb34a313cb9e967204800df888a))
* **gs:** Combat::Messages - non-combat message families as observer events ([#1586](https://github.com/elanthia-online/lich-5/issues/1586)) ([876987d](https://github.com/elanthia-online/lich-5/commit/876987d2e68d895054cfbd521e6a3bec4f899860))
* **gs:** creature library - abilities from session logs, limbs flags, triggers as hash of arrays ([#1623](https://github.com/elanthia-online/lich-5/issues/1623)) ([159147e](https://github.com/elanthia-online/lich-5/commit/159147eb25f6f6975ed808da70843a9565df57a2))
* **gs:** emit post-commit combat recorder receipts ([#1592](https://github.com/elanthia-online/lich-5/issues/1592)) ([3342837](https://github.com/elanthia-online/lich-5/commit/3342837fe78cd8965d20525464913c66218ea853))
* **gs:** expose exact server creature health from crtrStatus ([#1661](https://github.com/elanthia-online/lich-5/issues/1661)) ([e79965a](https://github.com/elanthia-online/lich-5/commit/e79965a1f51cc4fd3e4d362b3007ae555cfdcaaf))
* **gs:** Group.join, the follower's side of Group.add ([#1591](https://github.com/elanthia-online/lich-5/issues/1591)) ([0d20f04](https://github.com/elanthia-online/lich-5/commit/0d20f04096e1464bd647f784be0b88693bd9df64))
* **gs:** Lich::Gemstone::Bank, Currency refresh, and WEALTH parser lines ([#1581](https://github.com/elanthia-online/lich-5/issues/1581)) ([0229fdf](https://github.com/elanthia-online/lich-5/commit/0229fdf68e4475124e49cb6d552f97e03bd75c69))
* **gs:** Lich::Gemstone::Fog, the ways home on the spell and society readers ([#1584](https://github.com/elanthia-online/lich-5/issues/1584)) ([1623af2](https://github.com/elanthia-online/lich-5/commit/1623af2e5a5950af1c9dd13d6fdba4d0f0a77e86))
* **gs:** Lich::Gemstone::Mana.pulse, the MANA PULSE verb once ([#1580](https://github.com/elanthia-online/lich-5/issues/1580)) ([d876267](https://github.com/elanthia-online/lich-5/commit/d8762672c9f4aa563c4e8a17b6407595ca71c660))
* **gs:** Lich::Gemstone::Stance, a shared stance setter ([#1578](https://github.com/elanthia-online/lich-5/issues/1578)) ([0e7a13b](https://github.com/elanthia-online/lich-5/commit/0e7a13b4c23340720530e64a2d48bbc3086927d8))
* **gs:** Lich::Stash.wield and Stash.hands put named items into hands ([#1579](https://github.com/elanthia-online/lich-5/issues/1579)) ([3e50dc9](https://github.com/elanthia-online/lich-5/commit/3e50dc9d9f4e26183aa71943b408b3072aa596eb))
* **gs:** message definitions from the player supplement file ([#1608](https://github.com/elanthia-online/lich-5/issues/1608)) ([f038858](https://github.com/elanthia-online/lich-5/commit/f038858eaa4246375b79fb07230132fd01eb025c))
* **gs:** PSM command and results_regex readers, factored out of use ([#1583](https://github.com/elanthia-online/lich-5/issues/1583)) ([4bdb3af](https://github.com/elanthia-online/lich-5/commit/4bdb3af4ed4de9114535e33fe84a52ff62b5f79f))
* **gs:** society command readers, factored out of use ([#1589](https://github.com/elanthia-online/lich-5/issues/1589)) ([a2d8436](https://github.com/elanthia-online/lich-5/commit/a2d8436007311921f9d7925d05e6f9ee89953aa9))


### Bug Fixes

* **all:** bound move()'s remedy retries, record why a move failed, lift it into Lich::Common::Move ([#1622](https://github.com/elanthia-online/lich-5/issues/1622)) ([95b81c8](https://github.com/elanthia-online/lich-5/commit/95b81c8432cc79adfd0bbebf6d989053b3cf2a50))
* **all:** converge server_time_offset instead of resetting it every prompt ([#1663](https://github.com/elanthia-online/lich-5/issues/1663)) ([9b4ed1c](https://github.com/elanthia-online/lich-5/commit/9b4ed1c9845d3b82c1d75121b0fff66382a142fb))
* **all:** create detachable-client session file without --login ([#1656](https://github.com/elanthia-online/lich-5/issues/1656)) ([f7589cb](https://github.com/elanthia-online/lich-5/commit/f7589cbd52fbf04ff056d12b6536c9e94eb1ed94))
* **all:** creatures registry housekeeping independent of Combat::Tracker ([#1603](https://github.com/elanthia-online/lich-5/issues/1603)) ([13d4b1f](https://github.com/elanthia-online/lich-5/commit/13d4b1f6681f11b737df113c7a961fb4f39e3b93))
* **all:** fix spec stub race breaking FFI loads, gate WindowsCredentialManager to Windows (fixes [#1542](https://github.com/elanthia-online/lich-5/issues/1542)) ([#1573](https://github.com/elanthia-online/lich-5/issues/1573)) ([b231a1b](https://github.com/elanthia-online/lich-5/commit/b231a1b1601ca0521521fe128af021e12228f175))
* **all:** Initial Lich state update and detachable-client split GS/DR ([#1617](https://github.com/elanthia-online/lich-5/issues/1617)) ([236a9a2](https://github.com/elanthia-online/lich-5/commit/236a9a2c6974339927d68c7bd07895b3f785d8e5))
* **all:** Inventory.refresh waits out roundtime before sending ([#1688](https://github.com/elanthia-online/lich-5/issues/1688)) ([32bd445](https://github.com/elanthia-online/lich-5/commit/32bd445f3faa2b44fa21de1833477dda2688b16e))
* **all:** place effect-list.xml backups in the update snapshot folder ([#1606](https://github.com/elanthia-online/lich-5/issues/1606)) ([32e7881](https://github.com/elanthia-online/lich-5/commit/32e78819450ea18c5f0b62816b9aeb1801396147))
* **all:** plain-language lich5-update messages when GitHub fails ([#1687](https://github.com/elanthia-online/lich-5/issues/1687)) ([6e21605](https://github.com/elanthia-online/lich-5/commit/6e2160551a06dba1d349b3f6dc207526bf976ddd))
* **all:** retain discovery ownership through cleanup ([#1612](https://github.com/elanthia-online/lich-5/issues/1612)) ([ed662ca](https://github.com/elanthia-online/lich-5/commit/ed662ca763005f5e0b5577657c7824aa6d351cc0))
* **all:** setup_files uses content hash for cache freshness ([#1596](https://github.com/elanthia-online/lich-5/issues/1596)) ([#1599](https://github.com/elanthia-online/lich-5/issues/1599)) ([4968e45](https://github.com/elanthia-online/lich-5/commit/4968e45e92a239a375677e0f4767a67085925089))
* **all:** update puts to Lich.log ([#1630](https://github.com/elanthia-online/lich-5/issues/1630)) ([66e2581](https://github.com/elanthia-online/lich-5/commit/66e258110d4a4dec55bb499deee286d3e321b331))
* **dr:** DRC.play_song? keeps climbing and performance songs across instrument switches ([#1686](https://github.com/elanthia-online/lich-5/issues/1686)) ([d7bd511](https://github.com/elanthia-online/lich-5/commit/d7bd51176d78a98cec9e387202c02db59f823776))
* **dr:** DRCA.do_buffs filters day/night spells without mutating settings ([#1680](https://github.com/elanthia-online/lich-5/issues/1680)) ([2268ce0](https://github.com/elanthia-online/lich-5/commit/2268ce09aec808c4e02517700cacda6a4dc18fdb))
* **dr:** DRCI.get_item? confirms #&lt;id&gt; gets by the item id in hand ([#1674](https://github.com/elanthia-online/lich-5/issues/1674)) ([088fdc2](https://github.com/elanthia-online/lich-5/commit/088fdc2d817c1d7b72108962af68295495ef122b))
* **dr:** DRCI.tie_item? no longer reports an empty pouch as tied ([#1684](https://github.com/elanthia-online/lich-5/issues/1684)) ([0bd852b](https://github.com/elanthia-online/lich-5/commit/0bd852bc04e98bc2050f352b42ffb05c27dafb95))
* **dr:** DRCT.sell_item references the item through DRCI.item_ref ([#1675](https://github.com/elanthia-online/lich-5/issues/1675)) ([9171b51](https://github.com/elanthia-online/lich-5/commit/9171b518df812d3d53e17f3951305e0fa38a7200))
* **dr:** equipmentmanager energy bow handling ([#1662](https://github.com/elanthia-online/lich-5/issues/1662)) ([1fbd419](https://github.com/elanthia-online/lich-5/commit/1fbd41965a140c290eb40776ef57a5bc9b1d1e8f))
* **dr:** halt script when too distracted to turn recipe book ([#1625](https://github.com/elanthia-online/lich-5/issues/1625)) ([d192aa9](https://github.com/elanthia-online/lich-5/commit/d192aa9ef2588f5a9c45fc898db545faffe81995))
* **dr:** report when DRC.rummage can't read a container ([#1671](https://github.com/elanthia-online/lich-5/issues/1671)) ([25b3273](https://github.com/elanthia-online/lich-5/commit/25b327321a8f4b9ae1e2f4ffecf839a2a5331eba))
* **dr:** restore script halt in DRCC.get_crafting_item on missing item ([#1624](https://github.com/elanthia-online/lich-5/issues/1624)) ([ce61000](https://github.com/elanthia-online/lich-5/commit/ce610001ea0e56574f9273aab38c4c0e82d44904))
* **dr:** update HOW pattern to accommodate various soul states ([#1620](https://github.com/elanthia-online/lich-5/issues/1620)) ([1489414](https://github.com/elanthia-online/lich-5/commit/148941474e47db5be9d56798139fb5fcf4b2c6d1))
* **gs:** catalog missing deity-specific strike lines for Divine Wrath (335) ([#1598](https://github.com/elanthia-online/lich-5/issues/1598)) ([b79ceaf](https://github.com/elanthia-online/lich-5/commit/b79ceafe96a60c6b2ca8f711d86a4133afbad87f))
* **gs:** Combat defs add thrust as a basic attack ([#1615](https://github.com/elanthia-online/lich-5/issues/1615)) ([f8ea1f2](https://github.com/elanthia-online/lich-5/commit/f8ea1f20a73f6efa1a3628c01091114f77ee227d))
* **gs:** combat module - a stand-up message later in the chunk outranks an earlier knockdown crit ([#1595](https://github.com/elanthia-online/lich-5/issues/1595)) ([1bfa069](https://github.com/elanthia-online/lich-5/commit/1bfa069cfc37af67f77f8750113c0d52105d5943))
* **gs:** combat module - hunt-log audit: interrupted-swing resume, status attribution by event, spell-loss cause, live defs ([#1593](https://github.com/elanthia-online/lich-5/issues/1593)) ([6e49803](https://github.com/elanthia-online/lich-5/commit/6e49803506e012aab31684eb1c080fedb2316897))
* **gs:** combat module - Rysk/Dreadt log audit: Holy Weapon release model, held maneuver rolls, AoE roll attribution, live defs ([#1600](https://github.com/elanthia-online/lich-5/issues/1600)) ([ad35837](https://github.com/elanthia-online/lich-5/commit/ad3583780853dd2e8080977f9f48e6a7557b2dd3))
* **gs:** Group.broken? waits on Lich::Claim::Lock, the constant that exists ([#1588](https://github.com/elanthia-online/lich-5/issues/1588)) ([82b19fd](https://github.com/elanthia-online/lich-5/commit/82b19fd1e56268e0571d2c1cde2ec40e16bea89b))
* **gs:** infomon - a spell's start message refreshes a refreshable timer ([#1585](https://github.com/elanthia-online/lich-5/issues/1585)) ([8a08f26](https://github.com/elanthia-online/lich-5/commit/8a08f260036997400fc7aacb0e29b90894b33714))
* **gs:** Injured cache lives on the class and keys on an injury fingerprint ([#1582](https://github.com/elanthia-online/lich-5/issues/1582)) ([120d0f3](https://github.com/elanthia-online/lich-5/commit/120d0f3f5f55db8ffb29ba63d847d5b92f3fef88))
* **gs:** preserve group state after ambiguous disband reply ([#1629](https://github.com/elanthia-online/lich-5/issues/1629)) ([4382b7d](https://github.com/elanthia-online/lich-5/commit/4382b7dfbc19d0baa68d32ff7a7575c049453b15))
* **gs:** QStrike prices MSTRIKE's own stamina cost ([#1594](https://github.com/elanthia-online/lich-5/issues/1594)) ([b9df96c](https://github.com/elanthia-online/lich-5/commit/b9df96c4590dc90dc6b7d773f20bbb293d363820))
* **gs:** snapshot Effects registries so scripts can't break the XML parser ([#1672](https://github.com/elanthia-online/lich-5/issues/1672)) ([4064444](https://github.com/elanthia-online/lich-5/commit/40644449ea9ea2a117998ba0dddb6d087955ef64))
* **gs:** target ridden mounts before their first crtrStatus ([#1669](https://github.com/elanthia-online/lich-5/issues/1669)) ([4c541c1](https://github.com/elanthia-online/lich-5/commit/4c541c17b849d683ca29e13621f652595dce5cf9))
* **gs:** track spell cooldowns on the characters a spell locks out ([#1597](https://github.com/elanthia-online/lich-5/issues/1597)) ([f13df81](https://github.com/elanthia-online/lich-5/commit/f13df81bd0f7a55d121f57c03e11db7f2c6180a7))


### Refactoring

* **all:** do_client's command chain becomes an ordered registry ([#1628](https://github.com/elanthia-online/lich-5/issues/1628)) ([e8fd3f9](https://github.com/elanthia-online/lich-5/commit/e8fd3f94b617b145a9cff2ae8a181f4a651d6a35))
* **all:** extract UserDefs from DragonRealms CustomSubstitutions to Lich::Common ([#1605](https://github.com/elanthia-online/lich-5/issues/1605)) ([486ca66](https://github.com/elanthia-online/lich-5/commit/486ca661f457f8ea089e13f56a06f483c9dc1071))
* **all:** frontend markup translation moves to Lich::Common::Markup ([#1626](https://github.com/elanthia-online/lich-5/issues/1626)) ([cb77bd8](https://github.com/elanthia-online/lich-5/commit/cb77bd802db4b25a1545a7b7626cd9403f240bbb))
* **gs:** share PSM technique behaviour, fix cost/cooldown/buff/messaging gaps ([#1668](https://github.com/elanthia-online/lich-5/issues/1668)) ([78a1d12](https://github.com/elanthia-online/lich-5/commit/78a1d12e59de8a2cc72a3ed463e1b47ffd518008))

## [5.21.0](https://github.com/elanthia-online/lich-5/compare/v5.20.1...v5.21.0) (2026-09-09)


### Features

* **all:** add --active-session-dir to decouple Active Sessions coordination from --temp ([#1520](https://github.com/elanthia-online/lich-5/issues/1520)) ([dec50f2](https://github.com/elanthia-online/lich-5/commit/dec50f2c274905eca2641eb06b1acf43110d96fd))
* **all:** Add --refresh-characters and --add-character CLI flags ([#1504](https://github.com/elanthia-online/lich-5/issues/1504)) ([626c616](https://github.com/elanthia-online/lich-5/commit/626c61606d6c02004c01cbd9d25d299a0e75f645))
* **all:** add HTTPS web-login fallback for when EAccess (7910) is unreachable ([#1570](https://github.com/elanthia-online/lich-5/issues/1570)) ([3c65590](https://github.com/elanthia-online/lich-5/commit/3c6559032a277a5a5b9924f6cae4f447b14bb084))
* **all:** add read model for the inventoryManager extended feed ([#1524](https://github.com/elanthia-online/lich-5/issues/1524)) ([b6d24f5](https://github.com/elanthia-online/lich-5/commit/b6d24f511e7ca763bab56f9c62ca25a829e485d7))
* **all:** GUI add configurable frontend registry ([#1558](https://github.com/elanthia-online/lich-5/issues/1558)) ([4d88b18](https://github.com/elanthia-online/lich-5/commit/4d88b18c022f1506c2dc749f17cc4a44e98ac099))
* **dr:** [DRCC] add shared private-forge helpers ([#1560](https://github.com/elanthia-online/lich-5/issues/1560)) ([94c76c4](https://github.com/elanthia-online/lich-5/commit/94c76c44b706ed880eea1880349961b6c06be064))
* **dr:** non-destructive upsert for INV SEARCH / category scrapes (03 of 05) ([#1556](https://github.com/elanthia-online/lich-5/issues/1556)) ([14aa649](https://github.com/elanthia-online/lich-5/commit/14aa649a38147f89d5e9383965ec2ed015f613f2))
* **dr:** opt-in cambrinth charge distribution across configured items ([#1549](https://github.com/elanthia-online/lich-5/issues/1549)) ([6df598c](https://github.com/elanthia-online/lich-5/commit/6df598cc5bf8d6cf70c3f402676537c2310759b9))
* **dr:** player-supplied custom prep/cast/invoke messages ([#1528](https://github.com/elanthia-online/lich-5/issues/1528)) ([9c30bc0](https://github.com/elanthia-online/lich-5/commit/9c30bc0c93dd3435533d48dcac7d19c0264057fe))
* **dr:** populate GameObj from INV LIST full refresh (02 of 05) ([#1554](https://github.com/elanthia-online/lich-5/issues/1554)) ([0fcb506](https://github.com/elanthia-online/lich-5/commit/0fcb506ffda0ebd6652c606f6fd933ffae4152e6))
* **dr:** reconcile GameObj containers on hand pickup (04 of 05) ([#1557](https://github.com/elanthia-online/lich-5/issues/1557)) ([559bcfb](https://github.com/elanthia-online/lich-5/commit/559bcfb21f990bbc60dcac60883ca01cdcf9ce34))
* **gs:** creature template library - measured combat data, HP/speed censuses, messaging ([#1539](https://github.com/elanthia-online/lich-5/issues/1539)) ([f86104f](https://github.com/elanthia-online/lich-5/commit/f86104f473850a884b13b673944f7e66842ab0c3))


### Bug Fixes

* **all:** always report missing gems on stderr; only wait on a dialog without a tty ([#1544](https://github.com/elanthia-online/lich-5/issues/1544)) ([6facdbf](https://github.com/elanthia-online/lich-5/commit/6facdbf94aff2972b06b36de87e8d17d96d6265d))
* **all:** dispatch --help and --version before the GTK require ([#1546](https://github.com/elanthia-online/lich-5/issues/1546)) ([746b968](https://github.com/elanthia-online/lich-5/commit/746b968dd3ab8570a6b5948bb8d566d1bdf65595))
* **all:** enforce Script#pause at every blocking/mutating checkpoint ([#1537](https://github.com/elanthia-online/lich-5/issues/1537)) ([801eede](https://github.com/elanthia-online/lich-5/commit/801eededc69abd62aa1c9dfe6b8a66030f1d9069))
* **all:** global_def update deprecated method calls to include caller info ([#1550](https://github.com/elanthia-online/lich-5/issues/1550)) ([a5e1dce](https://github.com/elanthia-online/lich-5/commit/a5e1dce4268b4f8a020cdd49f1fbe0ee9b8dedac))
* **all:** normalize colons in Lich::Util.normalize_lookup ([#1561](https://github.com/elanthia-online/lich-5/issues/1561)) ([e303c95](https://github.com/elanthia-online/lich-5/commit/e303c952a4a8ed26d99cf322c24da2e6529c1017))
* **all:** Script.log respects --log-dir/LOG_DIR override; use File.join for paths in script.rb ([#1572](https://github.com/elanthia-online/lich-5/issues/1572)) ([173b973](https://github.com/elanthia-online/lich-5/commit/173b973a2a32fcd5e361d3512ebc13033506da29))
* **dr:** do not re-add a held item as worn inventory on inv scrape ([#1565](https://github.com/elanthia-online/lich-5/issues/1565)) ([3a59161](https://github.com/elanthia-online/lich-5/commit/3a591619633d9249def98a438f68486458261ac6))
* **dr:** drvariables add more data to VOL_MAP ([#1536](https://github.com/elanthia-online/lich-5/issues/1536)) ([874e2ab](https://github.com/elanthia-online/lich-5/commit/874e2ab45008da1cebbf6de7607bfc51bff8309c))
* **dr:** evict orphaned identity-index entries on a name-changing upsert ([#1566](https://github.com/elanthia-online/lich-5/issues/1566)) ([6f12688](https://github.com/elanthia-online/lich-5/commit/6f126888e32d66e8dac9e6d64a5bdec5ddb2fff8))
* **dr:** make INV LIST refresh atomic and warn on interruption (05 of 05) ([#1563](https://github.com/elanthia-online/lich-5/issues/1563)) ([3fdad33](https://github.com/elanthia-online/lich-5/commit/3fdad33028cdb56e1bd0b7bdb05ce9c522200b19))
* **dr:** match lowercase "it's already open" when opening a container ([#1553](https://github.com/elanthia-online/lich-5/issues/1553)) ([d14a4a9](https://github.com/elanthia-online/lich-5/commit/d14a4a95ea6587e54dbef8801e52d6187f74a7de))
* **dr:** normalize capitalized leading articles in inventory scrape names (01 of 05) ([#1555](https://github.com/elanthia-online/lich-5/issues/1555)) ([d959121](https://github.com/elanthia-online/lich-5/commit/d95912191ffad9ed6ddc650cd265cabc42458822))
* **dr:** pin capped skills to 34 in DRSkill.clear_mind ([#1548](https://github.com/elanthia-online/lich-5/issues/1548)) ([f74068e](https://github.com/elanthia-online/lich-5/commit/f74068ecc9427a2298708111604591ad037b534a))
* **dr:** refresh before_name/after_name on a name-preserving container move ([#1564](https://github.com/elanthia-online/lich-5/issues/1564)) ([5c4f597](https://github.com/elanthia-online/lich-5/commit/5c4f59797effa565516caa9824970dde47aea14b))
* **dr:** unpause the exact scripts safe_pause_list paused, by object ([#1574](https://github.com/elanthia-online/lich-5/issues/1574)) ([073d23a](https://github.com/elanthia-online/lich-5/commit/073d23a9d75b94029e9d08a7dfbd443335adc65c))
* **gs:** combat module - event defs, observer emissions, replay-verified parsing, SQLite recorder ([#1559](https://github.com/elanthia-online/lich-5/issues/1559)) ([e403631](https://github.com/elanthia-online/lich-5/commit/e4036317dbd2aa7b0dbc4a2797268bb8b5219b9d))
* **gs:** correct messaging drift in 13 crit table patterns ([#1547](https://github.com/elanthia-online/lich-5/issues/1547)) ([6ed847a](https://github.com/elanthia-online/lich-5/commit/6ed847afaf13b0414e93aa75936874ace93fd5ad))
* **gs:** Infomon xmlparser additional npc death messaging ([#1540](https://github.com/elanthia-online/lich-5/issues/1540)) ([867ed34](https://github.com/elanthia-online/lich-5/commit/867ed347be47c8047252617c1ad7826226e6f2c6))


### Documentation

* **all:** Add documentation badge links to README ([#1552](https://github.com/elanthia-online/lich-5/issues/1552)) ([772702f](https://github.com/elanthia-online/lich-5/commit/772702f868f18053006f2c324f70b9ffa3626e54))

## [5.20.1](https://github.com/elanthia-online/lich-5/compare/v5.20.0...v5.20.1) (2026-08-20)


### Bug Fixes

* **all:** bound EAccess auth with a timeout so a stalled SGE backend can't hang Lich silently ([#1502](https://github.com/elanthia-online/lich-5/issues/1502)) ([426878d](https://github.com/elanthia-online/lich-5/commit/426878d126c40a7a289282365a000325b628f5ff))
* **all:** Linux WINE and Wrayth FE detection ([#1517](https://github.com/elanthia-online/lich-5/issues/1517)) ([c735c32](https://github.com/elanthia-online/lich-5/commit/c735c327f1a2648dc1546e5c0f2d5220e1207b3f))
* **all:** preserve bundled display-state tags on quiet-suppressed chunks ([#1530](https://github.com/elanthia-online/lich-5/issues/1530)) ([28c8828](https://github.com/elanthia-online/lich-5/commit/28c88288d0df05c8d2f663affc64df362c2da461))
* **all:** update Gemstone game-code validations ([#1518](https://github.com/elanthia-online/lich-5/issues/1518)) ([49f2d7f](https://github.com/elanthia-online/lich-5/commit/49f2d7f33226970508fd4247b798f68bfdb65c5d))
* **all:** prevent a stray formatting character from appearing in Saga during quiet script output ([1532](https://github.com/elanthia-online/lich-5/pull/1532)) ([be68052](https://github.com/elanthia-online/lich-5/commit/be68052b8a39c280f1998a3e56233c34e83dab01))
* **dr:** make $safe_pause_lock holder immune to pause ([#1525](https://github.com/elanthia-online/lich-5/issues/1525)) ([517da01](https://github.com/elanthia-online/lich-5/commit/517da016a0ad03eb8a57ab3566b9bd47711f2d20))
* **gs:** combat module hardening - ordered processing, 22x faster parsing, double-count fix ([#1523](https://github.com/elanthia-online/lich-5/issues/1523)) ([6d8474a](https://github.com/elanthia-online/lich-5/commit/6d8474a610aa54f0bcfb0fdcd151232c44913db2))
* **gs:** critranks.rb tolerate nil table rows, fix reload!, index patterns … ([#1522](https://github.com/elanthia-online/lich-5/issues/1522)) ([e707ba5](https://github.com/elanthia-online/lich-5/commit/e707ba57ccdaded293b0b4a4948caeb925a069dd))

## [5.20.0](https://github.com/elanthia-online/lich-5/compare/v5.19.1...v5.20.0) (2026-08-12)


### Features

* **all:** --bind-address speaks the same keywords as --detachable-client ([#1461](https://github.com/elanthia-online/lich-5/issues/1461)) ([48e2296](https://github.com/elanthia-online/lich-5/commit/48e229664b923be97b866c44d182bd10e920066e))
* **all:** add concurrent runtime I/O and multi-client detach support ([#1459](https://github.com/elanthia-online/lich-5/issues/1459)) ([44cb27e](https://github.com/elanthia-online/lich-5/commit/44cb27ed15f4aaa0135de0ce19c389e3ab996bf0))
* **all:** Add forced script teardown command (06 of 06) ([#1479](https://github.com/elanthia-online/lich-5/issues/1479)) ([8f0772d](https://github.com/elanthia-online/lich-5/commit/8f0772dcdac73a7218f60989b342aec025e8f41b))
* **all:** Add supervised child script APIs (01 of 06) ([#1474](https://github.com/elanthia-online/lich-5/issues/1474)) ([6259b25](https://github.com/elanthia-online/lich-5/commit/6259b25114b3068ee970bd62fa867f4fb3f67d43))
* **all:** GUI Launcher Improvements ([#1463](https://github.com/elanthia-online/lich-5/issues/1463)) ([0d209c7](https://github.com/elanthia-online/lich-5/commit/0d209c7ef67aeb45281c576a0ff41a61cc39f7f5))
* **all:** teardown and distinguishable errors for Script.run_child ([#1501](https://github.com/elanthia-online/lich-5/issues/1501)) ([65ace54](https://github.com/elanthia-online/lich-5/commit/65ace5488cb014a8b014416f2d6b96665d5e4e3e))
* **dr:** capture room UID from &lt;nav&gt; tag; stop enforcing ShowRoomID; opt-in room-id placement ([#1491](https://github.com/elanthia-online/lich-5/issues/1491)) ([e5c852b](https://github.com/elanthia-online/lich-5/commit/e5c852b07fde40334142fc2dc45dbf023273e8a9))
* **dr:** DRCMM.moon_weapon_duration - read a moon weapon's remaining life ([#1483](https://github.com/elanthia-online/lich-5/issues/1483)) ([88b0ba3](https://github.com/elanthia-online/lich-5/commit/88b0ba3a16c50c851e3e97ca0ead44966d50b89d))
* **dr:** id-based creature tracking from crtrStatus + assess ([#1485](https://github.com/elanthia-online/lich-5/issues/1485)) ([5e1f9a5](https://github.com/elanthia-online/lich-5/commit/5e1f9a5dc99e658a8d76526282ad7ce880e467f9))
* **dr:** user-extensible boxes and trash receptacles (03 of 06) ([#1514](https://github.com/elanthia-online/lich-5/issues/1514)) ([a0994b3](https://github.com/elanthia-online/lich-5/commit/a0994b342a179665d39747009e6dd0bddaeba99a))
* **dr:** user-extensible flavor-text stripping (05 of 06) ([#1516](https://github.com/elanthia-online/lich-5/issues/1516)) ([9936c5c](https://github.com/elanthia-online/lich-5/commit/9936c5cf27768be523898f463a07bd11fae29ec1))
* **dr:** user-extensible scroll substitutions via settings (01 of 06) ([#1512](https://github.com/elanthia-online/lich-5/issues/1512)) ([3ad0d97](https://github.com/elanthia-online/lich-5/commit/3ad0d973b21c0722cdb3b1000392e8a643a7e644))
* **dr:** user-extensible summoned-weapon adjectives (04 of 06) ([#1515](https://github.com/elanthia-online/lich-5/issues/1515)) ([0d3cb0e](https://github.com/elanthia-online/lich-5/commit/0d3cb0ef336555b67c2a0c136e35ad921296ed4a))
* **gs:** gameobj add full_name matcher to type/sellable classification ([#1453](https://github.com/elanthia-online/lich-5/issues/1453)) ([0546bef](https://github.com/elanthia-online/lich-5/commit/0546bef56d55e504f15220228ce173239d18df39))


### Bug Fixes

* **all:** bound GemCheck alert dialogs with a timeout so they can't hang forever ([#1488](https://github.com/elanthia-online/lich-5/issues/1488)) ([291bfca](https://github.com/elanthia-online/lich-5/commit/291bfcac9a801efd28b8d0bb1d6a88c9b60d1031))
* **all:** compact client write queue instead of ending the session ([#1498](https://github.com/elanthia-online/lich-5/issues/1498)) ([bd3413b](https://github.com/elanthia-online/lich-5/commit/bd3413b787653a6d0e7c736cd263f77080cc8105))
* **all:** Coordinate script shutdown draining (03 of 06) ([#1476](https://github.com/elanthia-online/lich-5/issues/1476)) ([0ce5bae](https://github.com/elanthia-online/lich-5/commit/0ce5bae9807cced74ae76d62d05befffafba99ae))
* **all:** correct path-flag aliases and document all path options ([#1472](https://github.com/elanthia-online/lich-5/issues/1472)) ([db5e38d](https://github.com/elanthia-online/lich-5/commit/db5e38d504e56d3425ed7ffdf05eb12b20c64028))
* **all:** extract game-agnostic CreatureBase into lib/common ([#1484](https://github.com/elanthia-online/lich-5/issues/1484)) ([76f8052](https://github.com/elanthia-online/lich-5/commit/76f8052276f55eee5e02dd0578fdf7392178365d))
* **all:** harden detachable client teardown and escape init payload ([#1493](https://github.com/elanthia-online/lich-5/issues/1493)) ([84ce0fb](https://github.com/elanthia-online/lich-5/commit/84ce0fb3be7bc1c772c0089be5d2396bfff75af5))
* **all:** Harden script lifecycle ownership (05 of 06) ([#1478](https://github.com/elanthia-online/lich-5/issues/1478)) ([ec448f1](https://github.com/elanthia-online/lich-5/commit/ec448f1d2e29f94f21d6772b4072551a50e33def))
* **all:** Honor Simu-side teardown for 10 seconds ([#1505](https://github.com/elanthia-online/lich-5/issues/1505)) ([5b27c71](https://github.com/elanthia-online/lich-5/commit/5b27c717d3260bb5e48b30c862aa7686aa2b0e89))
* **all:** identify Genie as the frontend for headless launches ([#1490](https://github.com/elanthia-online/lich-5/issues/1490)) ([67e853e](https://github.com/elanthia-online/lich-5/commit/67e853e44037167a539ddb0daf4b1fd2e74d4b9d))
* **all:** no-op Gtk.lich_main_quit when no main loop is nested ([#1464](https://github.com/elanthia-online/lich-5/issues/1464)) ([0028738](https://github.com/elanthia-online/lich-5/commit/00287384042030c316f33fb3d84e780addce2d04))
* **all:** prevent empty/partial GameObj registry reads during mid-stream refresh ([#1370](https://github.com/elanthia-online/lich-5/issues/1370)) ([e9c5eda](https://github.com/elanthia-online/lich-5/commit/e9c5eda6df04305769f1ee85dace5aef361438db))
* **all:** resolve GameObj status visibility during staged  refresh ([#1497](https://github.com/elanthia-online/lich-5/issues/1497)) ([1b7067d](https://github.com/elanthia-online/lich-5/commit/1b7067da15287bc8f24d354f3edc89d9036a6653))
* **all:** restore detachable client disconnect notice to stdout ([#1492](https://github.com/elanthia-online/lich-5/issues/1492)) ([13b9142](https://github.com/elanthia-online/lich-5/commit/13b9142e870dd205f6d988720fb4b8ca5132dad6))
* **all:** scrub startup credentials once login completes ([#1499](https://github.com/elanthia-online/lich-5/issues/1499)) ([1805df4](https://github.com/elanthia-online/lich-5/commit/1805df4e09cdaa40d8aada11b56cecc9acc4206c))
* **all:** surface the underlying LoadError in dependency alerts ([#1480](https://github.com/elanthia-online/lich-5/issues/1480)) ([1fc7fc8](https://github.com/elanthia-online/lich-5/commit/1fc7fc8723eacdc6097df72aff2946d510af45ef))
* **all:** Synchronize script lifecycle transitions (02 of 06) ([#1475](https://github.com/elanthia-online/lich-5/issues/1475)) ([a6ff9a1](https://github.com/elanthia-online/lich-5/commit/a6ff9a149e3615734d8703f4b0ce944d1e903de6))
* **dr:** common-healing.rb -  DRCH.bind_wound: only dispose a dislodged item while it is in hand ([#1469](https://github.com/elanthia-online/lich-5/issues/1469)) ([422d5a7](https://github.com/elanthia-online/lich-5/commit/422d5a7843b2128269cfe20dd941a794b4c1a702))
* **dr:** equipmanager.rb - reliable ranged-weapon transitions - stow ammo after unload + verify offhand wield hand ([#1468](https://github.com/elanthia-online/lich-5/issues/1468)) ([a1555c0](https://github.com/elanthia-online/lich-5/commit/a1555c026e7c03a41201ab23fcfaf502cc05a27d))
* **dr:** preserve game RealID in room title (GS parity for ";display roomid title") ([#1500](https://github.com/elanthia-online/lich-5/issues/1500)) ([11e9837](https://github.com/elanthia-online/lich-5/commit/11e983770251079bef72587c57c3c58e6961b75b))
* **dr:** reduce symbol-torn scale scrolls to gettable noun ([#1506](https://github.com/elanthia-online/lich-5/issues/1506)) ([5230576](https://github.com/elanthia-online/lich-5/commit/5230576d542818f50411d09d425e8ffd651838cc))
* **dr:** Refine need_buffs? logic for non-recast spells to correctly check cyclic spells. ([#1503](https://github.com/elanthia-online/lich-5/issues/1503)) ([011c372](https://github.com/elanthia-online/lich-5/commit/011c372c9c75f01d647a0815681517d68f8c214f))
* **dr:** resolve no-UID rooms carrying a stored UID instead of returning nil ([#1467](https://github.com/elanthia-online/lich-5/issues/1467)) ([4ba59f3](https://github.com/elanthia-online/lich-5/commit/4ba59f399ffd906bb5200a285cc73f476bcfbab1))


### Refactoring

* **all:** rework map lookup and indexing, drop legacy mapdb formats ([#1495](https://github.com/elanthia-online/lich-5/issues/1495)) ([6d4cd14](https://github.com/elanthia-online/lich-5/commit/6d4cd1499d278415f6f7fdcdd2ccbe425a2ca0c2))
* **all:** Unify script execution and library loading (04 of 06) ([#1477](https://github.com/elanthia-online/lich-5/issues/1477)) ([9ed425a](https://github.com/elanthia-online/lich-5/commit/9ed425a186ecdb2a6fd33acdfa7d91eefc0cf9f7))

## [5.19.1](https://github.com/elanthia-online/lich-5/compare/v5.19.0...v5.19.1) (2026-07-20)


### Bug Fixes

* **all:** Quit Gtk.main cleanly ([#1455](https://github.com/elanthia-online/lich-5/issues/1455)) ([d25e152](https://github.com/elanthia-online/lich-5/commit/d25e152c3ec737b3ed7d35cb11dc05aa9334563f))
* **all:** Refactor regex to string comparisons for ARGV options ([#1456](https://github.com/elanthia-online/lich-5/issues/1456)) ([cec0f60](https://github.com/elanthia-online/lich-5/commit/cec0f60e6489a2c1ffa259975b3d4b159de30dc9))
* **all:** resilient ActiveSessions ownership + shutdown watchdog ([#1452](https://github.com/elanthia-online/lich-5/issues/1452)) ([1eaa043](https://github.com/elanthia-online/lich-5/commit/1eaa043f19a13d61ea963336edd6388d2957c223))
* **gs:** ingest newly-exposed mindState experience and roommeta room fields ([#1450](https://github.com/elanthia-online/lich-5/issues/1450)) ([3339e7d](https://github.com/elanthia-online/lich-5/commit/3339e7d5aebded21685b50121cec37f6d08fba5d))

## [5.19.0](https://github.com/elanthia-online/lich-5/compare/v5.18.0...v5.19.0) (2026-07-17)


### Features

* **all:** add central method to determine lich ver ([#1417](https://github.com/elanthia-online/lich-5/issues/1417)) ([12fd1c4](https://github.com/elanthia-online/lich-5/commit/12fd1c4ebe8f2327c0f7fe9f5da2da99a5368a62))
* **all:** Add character generator support via EAccess protocol ([#1384](https://github.com/elanthia-online/lich-5/issues/1384)) ([bf547a0](https://github.com/elanthia-online/lich-5/commit/bf547a0ff9e624a6d0d46f69cdb5ecef8174a8bc))
* **all:** add macOS limited gem recovery ([#1448](https://github.com/elanthia-online/lich-5/issues/1448)) ([70e8ef7](https://github.com/elanthia-online/lich-5/commit/70e8ef74f830daa3784681901049f7d42e755c22))
* **all:** Add modern script command shutdown method ([#1385](https://github.com/elanthia-online/lich-5/issues/1385)) ([04b4bf9](https://github.com/elanthia-online/lich-5/commit/04b4bf9ccd93b7e6f25edb48b19c1b94b2e44f30))
* **all:** add roomlinks/roommono toggles for room display ([#1438](https://github.com/elanthia-online/lich-5/issues/1438)) ([5baf15f](https://github.com/elanthia-online/lich-5/commit/5baf15f3da2ac8b2b15b2be20a384e9b8f83b002))
* **all:** keyword bind hosts for the detachable client (tailscale/lan/any) ([#1437](https://github.com/elanthia-online/lich-5/issues/1437)) ([bfca33f](https://github.com/elanthia-online/lich-5/commit/bfca33f7b2472079550de77d2d81583094acaf8c))
* **all:** Modify running? method to support optional exact matching of script names ([#1436](https://github.com/elanthia-online/lich-5/issues/1436)) ([b9ae46f](https://github.com/elanthia-online/lich-5/commit/b9ae46fe9aa3df4762f802634ec06b987e336b2f))
* **all:** self-healing gem requires ([#1439](https://github.com/elanthia-online/lich-5/issues/1439)) ([dca2039](https://github.com/elanthia-online/lich-5/commit/dca2039875b79e4a6c7c3e557f773b4ebcf54a5f))
* **all:** setup_files: support scripts/data/custom for user data overrides ([#1431](https://github.com/elanthia-online/lich-5/issues/1431)) ([13b82bc](https://github.com/elanthia-online/lich-5/commit/13b82bc8c8576418bfcedac1c28374eb634d4cab))
* **all:** various Saga FE compatibility tweaks ([#1443](https://github.com/elanthia-online/lich-5/issues/1443)) ([d407d8e](https://github.com/elanthia-online/lich-5/commit/d407d8e76aff834d79ac9b241d119b047769dca2))
* **dr:** Capture combat position from the balance status line ([#1400](https://github.com/elanthia-online/lich-5/issues/1400)) ([5881e4a](https://github.com/elanthia-online/lich-5/commit/5881e4a20d4b890eda46f3796bbece56bbe81185))
* **dr:** detect scheduled shutdown and expose it on DRParser ([#1409](https://github.com/elanthia-online/lich-5/issues/1409)) ([1da0406](https://github.com/elanthia-online/lich-5/commit/1da04062373d22ab76acce1129ee42aa0ce96a70))
* **dr:** Implement DRCA.need_buffs? method for buff checks ([#1428](https://github.com/elanthia-online/lich-5/issues/1428)) ([7e4d9e1](https://github.com/elanthia-online/lich-5/commit/7e4d9e1845fdfb1b6c7b4397844550732ea40ac5))
* **dr:** xmlparser: add structured parser for the assess (combat situation) stream ([#1413](https://github.com/elanthia-online/lich-5/issues/1413)) ([9fe9553](https://github.com/elanthia-online/lich-5/commit/9fe9553d7720bcd941e0b9d1e267cf1b204c46d3))
* **gs:** add creature template library ([#1427](https://github.com/elanthia-online/lich-5/issues/1427)) ([fd8b5ef](https://github.com/elanthia-online/lich-5/commit/fd8b5eff96f8ddee64a26c5d2610c731edc802f1))
* **gs:** creature xml additions ([#1425](https://github.com/elanthia-online/lich-5/issues/1425)) ([4889222](https://github.com/elanthia-online/lich-5/commit/48892224a6e84f8ef73796c93dadc8b4c4d90d1a))
* **main:** add --bind-address option to set listen socket address ([#1405](https://github.com/elanthia-online/lich-5/issues/1405)) ([bc82338](https://github.com/elanthia-online/lich-5/commit/bc82338abbd8cbf897476099feb3ee4a2f4b2970))


### Bug Fixes

* **all:** align --announce with --update for Ruby version ([#1447](https://github.com/elanthia-online/lich-5/issues/1447)) ([e20803c](https://github.com/elanthia-online/lich-5/commit/e20803c403678ddab7abef93170fb26cd29e89ae))
* **all:** bound long-session memory growth (index/hook/watchfor/buffer leaks) ([#1410](https://github.com/elanthia-online/lich-5/issues/1410)) ([85090d4](https://github.com/elanthia-online/lich-5/commit/85090d4df22cde3d2e8f662bb322315c6f8d2786))
* **all:** improve and harden shutdown ([#1416](https://github.com/elanthia-online/lich-5/issues/1416)) ([3b7d377](https://github.com/elanthia-online/lich-5/commit/3b7d3777d369e03e7ca46a87ec652e98583f41a8))
* **all:** increase read timeout on idle socket to 300 seconds ([#1426](https://github.com/elanthia-online/lich-5/issues/1426)) ([cbb06ad](https://github.com/elanthia-online/lich-5/commit/cbb06ade6e8d0d552e7b6dab61ff5063965528d5))
* **all:** Mapdb sort tags by downcase and original case ([#1433](https://github.com/elanthia-online/lich-5/issues/1433)) ([7621993](https://github.com/elanthia-online/lich-5/commit/76219936385014262c532cbd4c413342629078e5))
* **all:** minimum Ruby 4.0 required & migrate Ruby version check ([#1444](https://github.com/elanthia-online/lich-5/issues/1444)) ([0372f6b](https://github.com/elanthia-online/lich-5/commit/0372f6b83f561903fdd3a93609511568fac506c6))
* **all:** monkeypatch gi for memoryreleaser / asyncprocessor until patched upstream ([#1429](https://github.com/elanthia-online/lich-5/issues/1429)) ([56fe509](https://github.com/elanthia-online/lich-5/commit/56fe509119338a1bcb46e6e655956eda8c053636))
* **all:** pin lich directory for gemfile check ([#1423](https://github.com/elanthia-online/lich-5/issues/1423)) ([9b7bad0](https://github.com/elanthia-online/lich-5/commit/9b7bad0f9b502cf557786ed357888b6b4185d713))
* **all:** Show CLI login ARGV for SAL connections ([#1424](https://github.com/elanthia-online/lich-5/issues/1424)) ([071e285](https://github.com/elanthia-online/lich-5/commit/071e285b9131fd8937129860ff609cfe492d7a49))
* **all:** stop locking the load path at boot; keep Gemfile.lock in sync on self-update ([#1434](https://github.com/elanthia-online/lich-5/issues/1434)) ([d3da0eb](https://github.com/elanthia-online/lich-5/commit/d3da0ebb3b0a86a897f0b8c03f88f926661ec1c3))
* **all:** use bundler to check for required Ruby gems ([#1420](https://github.com/elanthia-online/lich-5/issues/1420)) ([7b98d2c](https://github.com/elanthia-online/lich-5/commit/7b98d2c5cc762e6c3a8c2a5adaeae47e4a2fbe29))
* **dr:** BalanceValue regex to match combat status lines ([#1398](https://github.com/elanthia-online/lich-5/issues/1398)) ([7f2448c](https://github.com/elanthia-online/lich-5/commit/7f2448cf756892f14a85aa3fd9f1ad0a08197718)), closes [#1394](https://github.com/elanthia-online/lich-5/issues/1394)
* **dr:** correct fix_standing infinite loop when standing is impossible ([#3668](https://github.com/elanthia-online/lich-5/issues/3668)) ([#1441](https://github.com/elanthia-online/lich-5/issues/1441)) ([29c3e22](https://github.com/elanthia-online/lich-5/commit/29c3e220e5d0dff3447173777be739bb361a6e9d))
* **dr:** equipmanager.rb - Fix unload weapon detection when AimTimerDialog tag is prepended ([#1414](https://github.com/elanthia-online/lich-5/issues/1414)) ([d18c667](https://github.com/elanthia-online/lich-5/commit/d18c6675d38a4165e4fddd76ea4f562507123cc2))
* **dr:** match (prone)/(sitting) posture detection under HidePostStrings ([#4529](https://github.com/elanthia-online/lich-5/issues/4529)) ([#1442](https://github.com/elanthia-online/lich-5/issues/1442)) ([3a1e824](https://github.com/elanthia-online/lich-5/commit/3a1e824cd8820babe2eca9e7f6c4fbf5d44e2ab4))
* **gs:** Currency add method to retrieve aevit event currency ([#1411](https://github.com/elanthia-online/lich-5/issues/1411)) ([53669a5](https://github.com/elanthia-online/lich-5/commit/53669a56d7549ee19f0c58228cc019352d348f75))
* **gs:** global_defs move() update regex for standing condition ([#1407](https://github.com/elanthia-online/lich-5/issues/1407)) ([2e172b2](https://github.com/elanthia-online/lich-5/commit/2e172b28004b116487223fa335af7594a0047102))
* **gs:** global_defs update pushStream regex to include 'reserve' id ([#1379](https://github.com/elanthia-online/lich-5/issues/1379)) ([cc76d50](https://github.com/elanthia-online/lich-5/commit/cc76d50b0e39fc1227bac3794b848d72fc20e564))
* **gs:** psms Warcry.available? correction ([#1387](https://github.com/elanthia-online/lich-5/issues/1387)) ([8414658](https://github.com/elanthia-online/lich-5/commit/84146585c8de01af97ca97bd9a966c6af379edb4))
* **gs:** Stash check result type before comparing regex for wear_to_inv ([#1430](https://github.com/elanthia-online/lich-5/issues/1430)) ([96c0bda](https://github.com/elanthia-online/lich-5/commit/96c0bda57ee73228dd538fc0fa5e09929276b98a))
* **gs:** xmlparser support new field exp, climate, terrain XML feeds ([#1388](https://github.com/elanthia-online/lich-5/issues/1388)) ([97d0474](https://github.com/elanthia-online/lich-5/commit/97d0474a8b371dd3171e1a4b3beb9db7ed0502fb))
* **main:** surface a failed Game.open in the connect timeout ([#1408](https://github.com/elanthia-online/lich-5/issues/1408)) ([c3a79fc](https://github.com/elanthia-online/lich-5/commit/c3a79fc281c0faabb7094fddb4dc94da7582ae59))


### Performance

* **all:** enumerate script subdirs with file glob ([#1397](https://github.com/elanthia-online/lich-5/issues/1397)) ([1a88720](https://github.com/elanthia-online/lich-5/commit/1a8872032cd93646d735742ea871c819ff5d92d2))
* **all:** migrate the server-stream parser from REXML to Ox, with pipe-mode benchmark harness and DR parser coverage ([#1396](https://github.com/elanthia-online/lich-5/issues/1396)) ([6366dc0](https://github.com/elanthia-online/lich-5/commit/6366dc037a851e5c3e51b6f8867fe22cde1f8355))
* **gs:** anchor Infomon parser regex unions to line start ([#1391](https://github.com/elanthia-online/lich-5/issues/1391)) ([7e04141](https://github.com/elanthia-online/lich-5/commit/7e041411b2801e019c6b5d53f985bb507096f002))

## [5.18.0](https://github.com/elanthia-online/lich-5/compare/v5.17.3...v5.18.0) (2026-06-08)


### Features

* **dr:** common-crafting add method for creating mechanisms ([#1375](https://github.com/elanthia-online/lich-5/issues/1375)) ([a341bb1](https://github.com/elanthia-online/lich-5/commit/a341bb1b174842056d6a32662ac4ccfe04c143b1))


### Bug Fixes

* **all:** rubocop custom cop ascii only cleanup ([#1382](https://github.com/elanthia-online/lich-5/issues/1382)) ([eab6757](https://github.com/elanthia-online/lich-5/commit/eab6757ffcefc876938738390a8534fc8d2bf836))
* **all:** stringproc normalize CRLF | CR to LF ([#1378](https://github.com/elanthia-online/lich-5/issues/1378)) ([04bd9ec](https://github.com/elanthia-online/lich-5/commit/04bd9ec519eedd784f56fbc75191e1d4e3382220))
* **dr:** equipmanager update to assume missing items aren't worn ([#1376](https://github.com/elanthia-online/lich-5/issues/1376)) ([4e32548](https://github.com/elanthia-online/lich-5/commit/4e325486b253566eee67588498b22e25e13cbcb9))
* **gs:** Infomon xmlparser additional npc death messaging ([#1326](https://github.com/elanthia-online/lich-5/issues/1326)) ([940894a](https://github.com/elanthia-online/lich-5/commit/940894a4c88f3f2b09e539237ed8372052c47d21))

## [5.17.3](https://github.com/elanthia-online/lich-5/compare/v5.17.2...v5.17.3) (2026-05-30)


### Bug Fixes

* **all:** Add sqlite busy timeout policy to core ([#1365](https://github.com/elanthia-online/lich-5/issues/1365)) ([c6bd57c](https://github.com/elanthia-online/lich-5/commit/c6bd57c5a5ae630ef835febdbacf591790d6f843))
* **all:** reorder shutdown ala MahtraDR and detect script teardown de… ([#1369](https://github.com/elanthia-online/lich-5/issues/1369)) ([5831d98](https://github.com/elanthia-online/lich-5/commit/5831d98fd60f0c1308547152d6ded0fd8ce436ff))
* **all:** Script module replace MemoryReleaser with GC.start for cleanup ([#1364](https://github.com/elanthia-online/lich-5/issues/1364)) ([9a89d26](https://github.com/elanthia-online/lich-5/commit/9a89d26a2e3a08ce032a251b4b7a2ed1e5274919))
* **all:** Script#kill remove GC.start and add optional instrumentation ([#1368](https://github.com/elanthia-online/lich-5/issues/1368)) ([0233e4b](https://github.com/elanthia-online/lich-5/commit/0233e4b30c769ffd6978159a6700f6b60dec1c72))

## [5.17.2](https://github.com/elanthia-online/lich-5/compare/v5.17.1...v5.17.2) (2026-05-24)


### Bug Fixes

* **all:** correct RP timing issue for release notes ([#1348](https://github.com/elanthia-online/lich-5/issues/1348)) ([b85f087](https://github.com/elanthia-online/lich-5/commit/b85f0877a95abdb640ea048686fbe8ba19272b90))
* **all:** gate object cleanup in GTK queue ([#1354](https://github.com/elanthia-online/lich-5/issues/1354)) ([4828aca](https://github.com/elanthia-online/lich-5/commit/4828acab5b2049467b4a266088dfdb2319ef0cb0))
* **all:** harden custom repo identity, collision, and contract boundaries ([#1333](https://github.com/elanthia-online/lich-5/issues/1333)) ([b3d5daf](https://github.com/elanthia-online/lich-5/commit/b3d5daf3db2ac08d54237673c3ed0e59ba67c32b))
* **all:** harden FeatureFlags for closed db handle ([#1335](https://github.com/elanthia-online/lich-5/issues/1335)) ([8195b73](https://github.com/elanthia-online/lich-5/commit/8195b737f55d6ca5d6436d591c6b1efe8fad1ee9))
* **all:** Improve shutdown session state handling ([#1359](https://github.com/elanthia-online/lich-5/issues/1359)) ([db8cf8f](https://github.com/elanthia-online/lich-5/commit/db8cf8f07f8a9fe7949b47b42b04d5eac7c9e9d3))
* **all:** non-ascii hygeine to address rubocop errors ([#1360](https://github.com/elanthia-online/lich-5/issues/1360)) ([a1dfea8](https://github.com/elanthia-online/lich-5/commit/a1dfea84f1532e6a76eccb2c431f3d7336a566cd))
* **all:** recover from cross-process zombie in ActiveSessions service ([#1355](https://github.com/elanthia-online/lich-5/issues/1355)) ([17642a5](https://github.com/elanthia-online/lich-5/commit/17642a52396e10dbc97b0a7d6fc022ebcf61db01))
* **all:** Remove debug log IO from heartbeat tick loop ([#1363](https://github.com/elanthia-online/lich-5/issues/1363)) ([475cefa](https://github.com/elanthia-online/lich-5/commit/475cefaeef3c2b3c97b32d9fab826261f1bb5ddd))
* **all:** stop SessionLifecycle before closing database on normal exit ([#1334](https://github.com/elanthia-online/lich-5/issues/1334)) ([2f0517f](https://github.com/elanthia-online/lich-5/commit/2f0517f269d642e149faf6b95c69bf3d2b0a4739))
* **all:** SynchronizedSocket write resilience and zombie client elimination ([#1338](https://github.com/elanthia-online/lich-5/issues/1338)) ([9c38b4d](https://github.com/elanthia-online/lich-5/commit/9c38b4d845c652098745cb99ef8bd4e26f06c1ce))
* **dr:** DRC text2num correction for thousand ([#1343](https://github.com/elanthia-online/lich-5/issues/1343)) ([ee3528e](https://github.com/elanthia-online/lich-5/commit/ee3528e3a8fb1224795b66d7ba22c95addb49da5))
* **gs:** Overwatch add REVEALED_EXPLODES regex pattern ([#1356](https://github.com/elanthia-online/lich-5/issues/1356)) ([9a14b70](https://github.com/elanthia-online/lich-5/commit/9a14b7052c2f4ea9d4f58e03e575b9be9537a9b9))
* **gs:** Stash add_to_bag result type check before regex compare ([#1357](https://github.com/elanthia-online/lich-5/issues/1357)) ([a6c1061](https://github.com/elanthia-online/lich-5/commit/a6c1061167ed97f1ee0a458b0972665ac8940589))

## [5.17.1](https://github.com/elanthia-online/lich-5/compare/v5.17.0...v5.17.1) (2026-05-07)


### Bug Fixes

* **all:** Add top-level parse_args/display_args bridge to global_defs ([#1346](https://github.com/elanthia-online/lich-5/issues/1346)) ([cca6322](https://github.com/elanthia-online/lich-5/commit/cca6322316b99d7b44bd97121d23e9d4e9adc24c))
* **all:** copy Gemfile and LICENSE during self-update ([#1345](https://github.com/elanthia-online/lich-5/issues/1345)) ([9d56522](https://github.com/elanthia-online/lich-5/commit/9d56522f12d96682bddd90f320cf1c1be00e18ca))
* **all:** enable heartbeat-driven failover for ActiveSessions service owner ([#1340](https://github.com/elanthia-online/lich-5/issues/1340)) ([eb69403](https://github.com/elanthia-online/lich-5/commit/eb694032c67b75a833f141b0c9fdb132a4b04031))
* **dr:** Add CORE_AUTOSTART sentinel to skip dependency.lic autostart helpers ([#1344](https://github.com/elanthia-online/lich-5/issues/1344)) ([c5db210](https://github.com/elanthia-online/lich-5/commit/c5db2103a39cd8ffc19ddd837fd6e34fb6f09ed7))
* **dr:** cache SlackBot users list to prevent API throttling ([#1342](https://github.com/elanthia-online/lich-5/issues/1342)) ([dd7a0c7](https://github.com/elanthia-online/lich-5/commit/dd7a0c702351f7033912ac4c4d88b86426cdcfb3))
* **dr:** replace undefined custom_require in check_moonwatch ([#1336](https://github.com/elanthia-online/lich-5/issues/1336)) ([70df672](https://github.com/elanthia-online/lich-5/commit/70df672f4ea0ed979238d950e92219ca99e67fde))
* **dr:** set_stance places 100 in the correct positional slot ([#1337](https://github.com/elanthia-online/lich-5/issues/1337)) ([2a1ac51](https://github.com/elanthia-online/lich-5/commit/2a1ac518615a9246a1c18bf7befd20af28a57b8b))
* **gs:** add support for RESERVE xml in GameObj.reserve ([#1341](https://github.com/elanthia-online/lich-5/issues/1341)) ([f95a728](https://github.com/elanthia-online/lich-5/commit/f95a728f2538c1f90703b63a5e87e6f7243b6765))
* **gs:** Infomon Status.cutthroat? Effect Debuff correction ([#1331](https://github.com/elanthia-online/lich-5/issues/1331)) ([1af00de](https://github.com/elanthia-online/lich-5/commit/1af00deec063841cae04857fda0b6e11dcbc456c))

## [5.17.0](https://github.com/elanthia-online/lich-5/compare/v5.16.2...v5.17.0) (2026-04-27)


### Features

* **all:** Add get_settings, get_data, start_scripts_if_available to core ([#1305](https://github.com/elanthia-online/lich-5/issues/1305)) ([605aef5](https://github.com/elanthia-online/lich-5/commit/605aef5a067e2082cded356cf885060b19e7815c))
* **all:** Add Map.apply_wayto_overrides for personal map overrides ([#1306](https://github.com/elanthia-online/lich-5/issues/1306)) ([3e0169c](https://github.com/elanthia-online/lich-5/commit/3e0169cebe07be1a70a0355144ee45fecd9b7f61))
* **all:** custom 3rd-party repo support for ScriptSync ([#1285](https://github.com/elanthia-online/lich-5/issues/1285)) ([a2167fc](https://github.com/elanthia-online/lich-5/commit/a2167fcb0936390ae38f26511ca8de24ffbb8f8d))
* **dr:** Add game flags and obsolete script warnings to DRInfomon startup ([#1307](https://github.com/elanthia-online/lich-5/issues/1307)) ([4f1f5fb](https://github.com/elanthia-online/lich-5/commit/4f1f5fbf7135d5c568369f4ebacb0cdcf5e4ae62))
* **dr:** Decouple SetupFiles from script-scoped echo and XML feed timing ([#1304](https://github.com/elanthia-online/lich-5/issues/1304)) ([56939e2](https://github.com/elanthia-online/lich-5/commit/56939e2651b76a135c49c83b10a20e01b5ba74c5))


### Bug Fixes

* **all:** address ActiveSessions lifecycle hot path feature-flag polling ([#1325](https://github.com/elanthia-online/lich-5/issues/1325)) ([1accc54](https://github.com/elanthia-online/lich-5/commit/1accc542fc64b0f86f24b5871a97b20e0968cb36))
* **all:** catch ECONNRESET in _puts and bound walk_to retry depth ([#1327](https://github.com/elanthia-online/lich-5/issues/1327)) ([1362072](https://github.com/elanthia-online/lich-5/commit/136207200fe3a1aca0543686d8d32a2ee486b1e7))
* **all:** enforce beta confirmation 10s timeout ([#1315](https://github.com/elanthia-online/lich-5/issues/1315)) ([6ad4ebb](https://github.com/elanthia-online/lich-5/commit/6ad4ebb1c2fcd2865d9573cd2d245f5119e44c6c))
* **all:** ensure SessionLifecycle.stop runs on abnormal exit ([#1317](https://github.com/elanthia-online/lich-5/issues/1317)) ([a835d19](https://github.com/elanthia-online/lich-5/commit/a835d19c2ffdf08d607edad46a38b21886eab8d0))
* **all:** improve MacOS keychain system check for older OS variants ([#1310](https://github.com/elanthia-online/lich-5/issues/1310)) ([2423bf2](https://github.com/elanthia-online/lich-5/commit/2423bf23c23584842a804d16ffb278f64125b501))
* **all:** prevent zombie server deadlock in Active Sessions accept loop ([#1302](https://github.com/elanthia-online/lich-5/issues/1302)) ([8e32538](https://github.com/elanthia-online/lich-5/commit/8e3253817f25d7a7e7f8433a3b5f348ded7557d1))
* **all:** safeguard gtk logo.png loading ([#1329](https://github.com/elanthia-online/lich-5/issues/1329)) ([f15237a](https://github.com/elanthia-online/lich-5/commit/f15237a9fdf31aa9c595f45e9492357a36360bd8))
* **all:** stub sync_all_repos to prevent leaked thread in games_spec ([#1311](https://github.com/elanthia-online/lich-5/issues/1311)) ([fa0d252](https://github.com/elanthia-online/lich-5/commit/fa0d25219002e581abbd3d89dd310dfd5e8d9ac4))
* **all:** use :__unset for --without-frontend CLI request YAML matches ([#1301](https://github.com/elanthia-online/lich-5/issues/1301)) ([b0b84d8](https://github.com/elanthia-online/lich-5/commit/b0b84d82a3527cef744e8138b6d1367ca6838806))
* **all:** use send(:respond) in StatusReporter fallback path ([#1316](https://github.com/elanthia-online/lich-5/issues/1316)) ([7b56363](https://github.com/elanthia-online/lich-5/commit/7b563634750f1a617b64f0c47e4ab792645cc6a1))
* **gs:** Add InnCheckedOut pattern to parser ([#1309](https://github.com/elanthia-online/lich-5/issues/1309)) ([2aca7e1](https://github.com/elanthia-online/lich-5/commit/2aca7e1c529ab317ece77e700ae92ab3345b76d4))
* **gs:** Claim corrections to handle mounts in room_players stream ([#1324](https://github.com/elanthia-online/lich-5/issues/1324)) ([ea08107](https://github.com/elanthia-online/lich-5/commit/ea0810701a7adcadc4ac2073e053790a627512b5))


### Refactoring

* **all:** CLI consolidation and --help cleanup ([#1314](https://github.com/elanthia-online/lich-5/issues/1314)) ([ad2e9d8](https://github.com/elanthia-online/lich-5/commit/ad2e9d8f0d3c8461c517fc235b4c49e16e3d16a3))
* **dr:** replace EquipmentManager verb_data hardcoded patterns with DRCI constants ([#1313](https://github.com/elanthia-online/lich-5/issues/1313)) ([088e968](https://github.com/elanthia-online/lich-5/commit/088e968a0d96404303dd3b7a07299b38e24ff0c3))

## [5.16.2](https://github.com/elanthia-online/lich-5/compare/v5.16.1...v5.16.2) (2026-03-29)


### Bug Fixes

* **all:** repair regression on gui button reenable from refactor ([#1297](https://github.com/elanthia-online/lich-5/issues/1297)) ([f10b1f9](https://github.com/elanthia-online/lich-5/commit/f10b1f95f4c1f0720505d5823e43f334b3c12d62))

## [5.16.1](https://github.com/elanthia-online/lich-5/compare/v5.16.0...v5.16.1) (2026-03-29)


### Bug Fixes

* **all:** fix three revert bugs in SnapshotManager ([#1289](https://github.com/elanthia-online/lich-5/issues/1289)) ([fa87aa0](https://github.com/elanthia-online/lich-5/commit/fa87aa0e8a804343be329145ab147d8f738b886c))
* **all:** guard nil release asset and validate before deleting lib/ ([#1290](https://github.com/elanthia-online/lich-5/issues/1290)) ([b8e3002](https://github.com/elanthia-online/lich-5/commit/b8e3002e206771b1a6937ddcdb1d630e01600b84))
* **all:** guard nil stable version in beta channel resolution ([#1291](https://github.com/elanthia-online/lich-5/issues/1291)) ([c5c42c6](https://github.com/elanthia-online/lich-5/commit/c5c42c6a5e5042a97aeb250a0c8e142259cb830a))
* **all:** narrow safe_write rollback scope so cleanup failure preserves successful write ([#1287](https://github.com/elanthia-online/lich-5/issues/1287)) ([8974813](https://github.com/elanthia-online/lich-5/commit/8974813089c3fd274a62dc049336792be89e7421))
* **all:** remove dead code in BranchInstaller ([#1292](https://github.com/elanthia-online/lich-5/issues/1292)) ([b3c480a](https://github.com/elanthia-online/lich-5/commit/b3c480a18245ccb37060effd6e65597758e098b3))
* **dr:** forward vitality and dead fields in perceive_health ([#1288](https://github.com/elanthia-online/lich-5/issues/1288)) ([cad008c](https://github.com/elanthia-online/lich-5/commit/cad008c24736fce9370f1807f5d1a71c5ff8e688))

## [5.16.0](https://github.com/elanthia-online/lich-5/compare/v5.15.1...v5.16.0) (2026-03-28)


### Features

* **all:** Add active sessions API ([#1274](https://github.com/elanthia-online/lich-5/issues/1274)) ([094c355](https://github.com/elanthia-online/lich-5/commit/094c355c05a29eefc1ffc23a565b6505b0c6615a))
* **all:** add core classes, ScriptSync, and login auto-sync ([#1273](https://github.com/elanthia-online/lich-5/issues/1273)) ([3ccdfb3](https://github.com/elanthia-online/lich-5/commit/3ccdfb38076c5717f9bbdb867af77c26ba0fcdd7))
* **all:** Add session status CLI query ([#1276](https://github.com/elanthia-online/lich-5/issues/1276)) ([91e90f7](https://github.com/elanthia-online/lich-5/commit/91e90f7c4c36cb1620c0c710acf59428172cd0ba))
* **all:** configurable debug log retention ([#1282](https://github.com/elanthia-online/lich-5/issues/1282)) ([03d908d](https://github.com/elanthia-online/lich-5/commit/03d908d6fc433546095594fd27f955969e2803df))
* **all:** session summary store and reporting ([#1247](https://github.com/elanthia-online/lich-5/issues/1247)) ([36ec701](https://github.com/elanthia-online/lich-5/commit/36ec70170e7acb6e56c6da2e78d7fe6f08a7861a))
* **dr:** common-healing.rb - add vitality parsing to HealthResult ([#1265](https://github.com/elanthia-online/lich-5/issues/1265)) ([8a65de0](https://github.com/elanthia-online/lich-5/commit/8a65de0d705a86c42b8fbbf6396f0f80232d32fc))


### Bug Fixes

* **all:** handle auth exceptions in manual login to prevent hang on bad password ([#1267](https://github.com/elanthia-online/lich-5/issues/1267)) ([05dfe30](https://github.com/elanthia-online/lich-5/commit/05dfe306dd9a2d64f54d97b0dc14511e00a8be03))
* **all:** log and re-raise unexpected errors in saved login auth handler ([#1271](https://github.com/elanthia-online/lich-5/issues/1271)) ([5ea9501](https://github.com/elanthia-online/lich-5/commit/5ea950199d83ddc97fb5aa241d70e42a71c9d0bd))
* **all:** Persistent Launcher re-enable play button post launch ([#1269](https://github.com/elanthia-online/lich-5/issues/1269)) ([72d532f](https://github.com/elanthia-online/lich-5/commit/72d532f43b0f12fd925ca75e2f7d9447a72508a1))
* **all:** Restore manual login behaviors to not require saved entry t… ([#1270](https://github.com/elanthia-online/lich-5/issues/1270)) ([5eb6d4f](https://github.com/elanthia-online/lich-5/commit/5eb6d4f3c492a6a9961a55a785100eed06ec965a))
* **all:** set SO_REUSEADDR before bind to allow immediate port reuse ([#1268](https://github.com/elanthia-online/lich-5/issues/1268)) ([9db4b6b](https://github.com/elanthia-online/lich-5/commit/9db4b6be4882b300bf5531e7020aa2808d9d13ab))
* **dr:** buffer_room_objs missed split components with leading stream tags ([#1284](https://github.com/elanthia-online/lich-5/issues/1284)) ([e858d91](https://github.com/elanthia-online/lich-5/commit/e858d91746075d1c5b713826e9683ef5710c3f73))
* **dr:** common-items.rb - get_item_unsafe false positives via XML feed verification ([#1286](https://github.com/elanthia-online/lich-5/issues/1286)) ([b3c286f](https://github.com/elanthia-online/lich-5/commit/b3c286f38442007098ab3038dcfbf804f9fb57c0))
* **dr:** common-items.rb - move pattern from failure to success block ([#1262](https://github.com/elanthia-online/lich-5/issues/1262)) ([7209d3a](https://github.com/elanthia-online/lich-5/commit/7209d3add9a908c3f377b16fb207b49b3f783a7d))
* **gs:** Infomon xmlparser additional npc death messaging ([#1275](https://github.com/elanthia-online/lich-5/issues/1275)) ([517f7cf](https://github.com/elanthia-online/lich-5/commit/517f7cfa77d86cc44e2bcb40cf7f6e4bf39700f3))
* **gs:** Infomon xmlparser additional npc death messaging ([#1281](https://github.com/elanthia-online/lich-5/issues/1281)) ([d66dc50](https://github.com/elanthia-online/lich-5/commit/d66dc50b76712147c7ec082c1476e64f0f46d620))


### Documentation

* **all:** add DeepWiki auto-docs ([#1280](https://github.com/elanthia-online/lich-5/issues/1280)) ([f9cbd45](https://github.com/elanthia-online/lich-5/commit/f9cbd45bcbebe126078dde94f2518d6fc4840e51))

## [5.15.1](https://github.com/elanthia-online/lich-5/compare/v5.15.0...v5.15.1) (2026-03-16)


### Bug Fixes

* **all:** add timeout safety to fput to prevent infinite hangs ([#1261](https://github.com/elanthia-online/lich-5/issues/1261)) ([79176c3](https://github.com/elanthia-online/lich-5/commit/79176c3b07c46fe4fed920ed70714bc23b4b3913))
* **all:** guard against broken pipe errors in Game._puts and send_to_client ([#1260](https://github.com/elanthia-online/lich-5/issues/1260)) ([995cefd](https://github.com/elanthia-online/lich-5/commit/995cefd3ade131c5a819e3a6f649f7a2e4f95470))
* **all:** Mutli-launch persistent login GUI ([#1245](https://github.com/elanthia-online/lich-5/issues/1245)) ([3e4a873](https://github.com/elanthia-online/lich-5/commit/3e4a873131311e57da32f029ccb2a9e70bc5211d))
* **all:** Remove Windows OS CMD prompt flash ([#1255](https://github.com/elanthia-online/lich-5/issues/1255)) ([26b7581](https://github.com/elanthia-online/lich-5/commit/26b7581394d48d821e235c33050b274bf2d246ec))
* **dr:** add bounded recursion depth limits to 9 methods ([#1257](https://github.com/elanthia-online/lich-5/issues/1257)) ([fea0776](https://github.com/elanthia-online/lich-5/commit/fea0776172c0aa64e8cf0bf0c47fed407478ee00))
* **dr:** anchor stow success pattern to prevent fan close recovery bypass ([#1254](https://github.com/elanthia-online/lich-5/issues/1254)) ([c96933d](https://github.com/elanthia-online/lich-5/commit/c96933dee8f15be6409530592a42b021c8bcf259))
* **dr:** stow_helper failure detection + unload_weapon ammo recovery ([#1259](https://github.com/elanthia-online/lich-5/issues/1259)) ([d010383](https://github.com/elanthia-online/lich-5/commit/d0103835bf18f595440ef22743ee0164254ae373))


### Refactoring

* **all:** reorganize specs to mirror lib/ and fix spec issues ([#1250](https://github.com/elanthia-online/lich-5/issues/1250)) ([32ed5ac](https://github.com/elanthia-online/lich-5/commit/32ed5ac4fa4c6bc425d240774bfa239957c33ee7))
* **dr:** consolidate DRCI/EquipmentManager patterns, YARD docs, bug fixes ([#1256](https://github.com/elanthia-online/lich-5/issues/1256)) ([375b9a0](https://github.com/elanthia-online/lich-5/commit/375b9a0a7640c370a0a437ce822843dbe67436df))
* **dr:** DRY extraction of duplicated patterns in DRCI/EquipmentManager ([#1258](https://github.com/elanthia-online/lich-5/issues/1258)) ([82e613b](https://github.com/elanthia-online/lich-5/commit/82e613b44a8cd0ce39954299079f58b82b8178ff))


### Documentation

* **all:** add YARD documentation style guide and .yardopts ([#1252](https://github.com/elanthia-online/lich-5/issues/1252)) ([5915eda](https://github.com/elanthia-online/lich-5/commit/5915eda658141e17ce9a939d76ffeaa864c77ef2))

## [5.15.0](https://github.com/elanthia-online/lich-5/compare/v5.14.2...v5.15.0) (2026-03-09)


### Features

* **all:** add InstanceSettings for core Settings API access ([#1233](https://github.com/elanthia-online/lich-5/issues/1233)) ([6de17eb](https://github.com/elanthia-online/lich-5/commit/6de17eb36119f78a34b8ba3f6ee4ac16e1071b9e))
* **gs:** Overwatch module into core ([#1201](https://github.com/elanthia-online/lich-5/issues/1201)) ([70dee4b](https://github.com/elanthia-online/lich-5/commit/70dee4bd617de4ee8c38ec8b585fc9a56fd100b5))


### Bug Fixes

* **all:** Exit quickly on CLI authentication failure ([#1237](https://github.com/elanthia-online/lich-5/issues/1237)) ([f177cd0](https://github.com/elanthia-online/lich-5/commit/f177cd0f5434139767d0b3494a4640bf1d480a1d))
* **all:** fix GameObj container initialization and add clear_all_containers ([#1226](https://github.com/elanthia-online/lich-5/issues/1226)) ([2a9a6da](https://github.com/elanthia-online/lich-5/commit/2a9a6daa6a9327e903e8f1dc59d0421b290970bd))
* **all:** GameObj object dedupe & GC ([#1234](https://github.com/elanthia-online/lich-5/issues/1234)) ([6a48812](https://github.com/elanthia-online/lich-5/commit/6a4881280aa7f656aee103fdd92c37e72fd5dfe2))
* **all:** script.rb show Script.kill source ([#1235](https://github.com/elanthia-online/lich-5/issues/1235)) ([fbbf04c](https://github.com/elanthia-online/lich-5/commit/fbbf04cf02cdbb3cabda3f163d6094c6bcd78d36))
* **all:** suppress wine detection noise and skip when unneeded ([#1244](https://github.com/elanthia-online/lich-5/issues/1244)) ([dfcd813](https://github.com/elanthia-online/lich-5/commit/dfcd81395d7a827d088654579e810924a28c283a))
* **dr:** DR modules fixes and enhancements ([#1232](https://github.com/elanthia-online/lich-5/issues/1232)) ([4c63805](https://github.com/elanthia-online/lich-5/commit/4c63805bb3f5aca6c059d9b3922ce8b85b8fe60d))
* **gs:** Bounty parser fix regex pattern for skin retrieval task ([#1242](https://github.com/elanthia-online/lich-5/issues/1242)) ([d480143](https://github.com/elanthia-online/lich-5/commit/d4801435018b6f988ab5db4b3d74318f11668205))
* **gs:** psms.rb add additional failure matches ([#1238](https://github.com/elanthia-online/lich-5/issues/1238)) ([4ce94d2](https://github.com/elanthia-online/lich-5/commit/4ce94d247132a9c26dd4285f30e048ee3702e769))


### Refactoring

* **all:** Add frontend registry for capability-based configuration ([#1223](https://github.com/elanthia-online/lich-5/issues/1223)) ([c1dcc19](https://github.com/elanthia-online/lich-5/commit/c1dcc192233a02d131de19d9723e100876abb862))
* **all:** Consolidate authentication code under lib/common/authentication ([#1240](https://github.com/elanthia-online/lich-5/issues/1240)) ([14a2ce3](https://github.com/elanthia-online/lich-5/commit/14a2ce3c59fbacdfc5e43793ea98a332b9de7430))
* **dr:** Comprehensive DR modules refactor ([#1231](https://github.com/elanthia-online/lich-5/issues/1231)) ([9bc7914](https://github.com/elanthia-online/lich-5/commit/9bc79144d09bd27aed927044a19c0da575642eab))
* **dr:** dragonrealms drinfomon audit - DRY/SOLID/robustness improvements ([#1243](https://github.com/elanthia-online/lich-5/issues/1243)) ([0478671](https://github.com/elanthia-online/lich-5/commit/04786718e8136394239193a2516f5979f83e539f))
* **dr:** use yaml wire-brush-number in repair_own_tools ([#1241](https://github.com/elanthia-online/lich-5/issues/1241)) ([931a579](https://github.com/elanthia-online/lich-5/commit/931a579db0412f683577c927248db87baeb4819e))

## [5.14.2](https://github.com/elanthia-online/lich-5/compare/v5.14.1...v5.14.2) (2026-02-18)


### Bug Fixes

* **all:** add retry with exponential backoff for all login authentication ([#1205](https://github.com/elanthia-online/lich-5/issues/1205)) ([ff365ef](https://github.com/elanthia-online/lich-5/commit/ff365ef783cdd6803ce01e811b6ecf2cb5937859))
* **all:** update.rb allow for bugfix betas and branch updates ([#1211](https://github.com/elanthia-online/lich-5/issues/1211)) ([2d60245](https://github.com/elanthia-online/lich-5/commit/2d602450d38c19724b09fa9527776a49a642f907))
* **gs:** infomon.rb bug in _key transformation ([#1216](https://github.com/elanthia-online/lich-5/issues/1216)) ([46bfc81](https://github.com/elanthia-online/lich-5/commit/46bfc811d41bb3d0d80911b9e64b6fb6ca13186b))

## [5.14.1](https://github.com/elanthia-online/lich-5/compare/v5.14.0...v5.14.1) (2026-02-12)


### Bug Fixes

* **all:** change encodings in main.rb to wizard FE only ([#1199](https://github.com/elanthia-online/lich-5/issues/1199)) ([fe43007](https://github.com/elanthia-online/lich-5/commit/fe4300702392b8b4c1720ac3f988cc2fa56d2bf9))
* **all:** Change server_time_offset in XMLParser to be float instead of int ([#1184](https://github.com/elanthia-online/lich-5/issues/1184)) ([2e26e8e](https://github.com/elanthia-online/lich-5/commit/2e26e8ea7af4c8ccb208af19a806a9005e8d7526))
* **gs:** Infomon parser.rb bug in EnhanciveEnd ([#1198](https://github.com/elanthia-online/lich-5/issues/1198)) ([fe20c7b](https://github.com/elanthia-online/lich-5/commit/fe20c7b069157f4e244f19d376a117fa0c6f11a0))
* **gs:** Infomon parser.rb update Account.subscription/type ([#1192](https://github.com/elanthia-online/lich-5/issues/1192)) ([698d1da](https://github.com/elanthia-online/lich-5/commit/698d1daf7da2d50fa330f84f4f60180e7ec21033))
* **gs:** spell.rb add last_cast to track last time casted ([#1193](https://github.com/elanthia-online/lich-5/issues/1193)) ([67115dd](https://github.com/elanthia-online/lich-5/commit/67115dd0b6bfbedc118de0740dc61f57603740a0))
* **gs:** stash.rb additional improvements with ReadyList/StowList ([#1197](https://github.com/elanthia-online/lich-5/issues/1197)) ([5ef1c85](https://github.com/elanthia-online/lich-5/commit/5ef1c859f188f506af2c7b29faa2b7b344035e21))

## [5.14.0](https://github.com/elanthia-online/lich-5/compare/v5.13.6...v5.14.0) (2026-02-07)


### Features

* **all:** Add Genie map cross-reference fields to the DragonRealms map data model ([#1169](https://github.com/elanthia-online/lich-5/issues/1169)) ([1e7c1dd](https://github.com/elanthia-online/lich-5/commit/1e7c1dde11025e5fe8bdbdf9f562f97bb4a84a2c))
* **dr:** DRExpMonitor move into core lich ([#1154](https://github.com/elanthia-online/lich-5/issues/1154)) ([48524b9](https://github.com/elanthia-online/lich-5/commit/48524b9a1bef7089f371df5bb0073792ef287023))
* **gs:** add Enhancive module for enhancive item bonus tracking ([#1113](https://github.com/elanthia-online/lich-5/issues/1113)) ([61cff8f](https://github.com/elanthia-online/lich-5/commit/61cff8f7fb0155c6ebf8096186bed1cd8fc023e9))
* **gs:** add QStrike module for optimal stamina-based RT reduction ([#1114](https://github.com/elanthia-online/lich-5/issues/1114)) ([b10af81](https://github.com/elanthia-online/lich-5/commit/b10af81f1ec8ad6143f58e1565968312d469a62e))


### Bug Fixes

* **all:** map_base.rb sort JSON better ([#1171](https://github.com/elanthia-online/lich-5/issues/1171)) ([7e60e68](https://github.com/elanthia-online/lich-5/commit/7e60e68c1dc310ebe87a10cbf25696287cf7f4bc))
* **all:** remove strip! from settingsInfo replacement ([#1161](https://github.com/elanthia-online/lich-5/issues/1161)) ([aef52ad](https://github.com/elanthia-online/lich-5/commit/aef52add62c47daa73579ac69e13db0352c34cdd))
* **dr:** logbook_item recovery when crafted item not in hand ([#1175](https://github.com/elanthia-online/lich-5/issues/1175)) ([da18fa9](https://github.com/elanthia-online/lich-5/commit/da18fa95e602fdae0ee1cc256212fed4eaaba00d))
* **gs:** stash.rb ReadyList sheath handling and update inventory checks ([#1166](https://github.com/elanthia-online/lich-5/issues/1166)) ([7aeec90](https://github.com/elanthia-online/lich-5/commit/7aeec90f8faf8a4cef881317ab7719d6858c7b78))
* **gs:** xmlparser.rb capture additional death messaging ([#1158](https://github.com/elanthia-online/lich-5/issues/1158)) ([02293d1](https://github.com/elanthia-online/lich-5/commit/02293d1ce3b771a02b7a37176158b0ec4e09c766))


### Refactoring

* **all:** Centralize frontend capability checks in Frontend module ([#1170](https://github.com/elanthia-online/lich-5/issues/1170)) ([26e4e00](https://github.com/elanthia-online/lich-5/commit/26e4e003429a3577e4e025aed5917ceaba2bee58))
* **all:** Map update for robustness and maintainability ([#1163](https://github.com/elanthia-online/lich-5/issues/1163)) ([b803822](https://github.com/elanthia-online/lich-5/commit/b8038229e80b84c9d47577e8865b2970ce65e565))
* **all:** Refactor game initialization process ([#1162](https://github.com/elanthia-online/lich-5/issues/1162)) ([b90bcf9](https://github.com/elanthia-online/lich-5/commit/b90bcf97be6a404da1db6d238ad70aa7857ce958))

## [5.13.6](https://github.com/elanthia-online/lich-5/compare/v5.13.5...v5.13.6) (2026-01-26)


### Bug Fixes

* **all:** allow --add-account to run without yaml and dat ([#1143](https://github.com/elanthia-online/lich-5/issues/1143)) ([ca48153](https://github.com/elanthia-online/lich-5/commit/ca48153f36c96d70728142d1e5621ed82b2e7750))
* **all:** Allow hmr to work on global_defs.rb ([#1156](https://github.com/elanthia-online/lich-5/issues/1156)) ([b077c8a](https://github.com/elanthia-online/lich-5/commit/b077c8a6fca3cd6059606a834014b3b25b6cb3a3))
* **all:** enable --login for multi-variable custom launch commands ([#1144](https://github.com/elanthia-online/lich-5/issues/1144)) ([0464b2d](https://github.com/elanthia-online/lich-5/commit/0464b2d2e781a4aed1e1d8469bbd54689272ca62))
* **all:** messaging.rb return "" for xml_encode with Wizard ([#1147](https://github.com/elanthia-online/lich-5/issues/1147)) ([96a5a7f](https://github.com/elanthia-online/lich-5/commit/96a5a7f17b2f6d57ec456a2fcf798bf8c76a2a7c))
* **all:** prevent closing connection on module reload ([#1148](https://github.com/elanthia-online/lich-5/issues/1148)) ([2540a14](https://github.com/elanthia-online/lich-5/commit/2540a1497fd301996be3e0d8466b1b065979b733))
* **all:** update.rb pervent update if MIN_RUBY not met ([#1146](https://github.com/elanthia-online/lich-5/issues/1146)) ([24b5173](https://github.com/elanthia-online/lich-5/commit/24b5173a55400f4fff78d7f3677a85912de239cf))
* **dr:** add buffering for multiline room players ([#1151](https://github.com/elanthia-online/lich-5/issues/1151)) ([c7c2cc7](https://github.com/elanthia-online/lich-5/commit/c7c2cc78459e01b1507f0469dbca43eb631bc0de))
* **dr:** add verify_script def here instead of depending on dependency ([#1155](https://github.com/elanthia-online/lich-5/issues/1155)) ([21560de](https://github.com/elanthia-online/lich-5/commit/21560de0c7ccebb3cd1c6259c78de3eea7e801b4))
* **dr:** buffer split room obj lines and merge instead of appending closing tag to broken line ([#1149](https://github.com/elanthia-online/lich-5/issues/1149)) ([b8dd4a2](https://github.com/elanthia-online/lich-5/commit/b8dd4a2f3d25f45d89843eb58624db4e07f246d6))
* **gs:** infomon.rb added updated_at field to upsert_batch ([#1145](https://github.com/elanthia-online/lich-5/issues/1145)) ([ff2b4b5](https://github.com/elanthia-online/lich-5/commit/ff2b4b551e4f9438c9a28c74fd98ed1c15c6a9e2))
* **gs:** readylist.rb check method fix when dead ([#1153](https://github.com/elanthia-online/lich-5/issues/1153)) ([29729f4](https://github.com/elanthia-online/lich-5/commit/29729f45fa731af2a74d21bc48daa45fd0988f48))
* **gs:** stowlist.rb check method fix when dead ([#1152](https://github.com/elanthia-online/lich-5/issues/1152)) ([ddf3a12](https://github.com/elanthia-online/lich-5/commit/ddf3a12472ab026ab8fb74e1610a3bb50f38c220))

## [5.13.5](https://github.com/elanthia-online/lich-5/compare/v5.13.4...v5.13.5) (2026-01-16)


### Bug Fixes

* **all:** add --gs and --dr, refactor argv_options to helpers ([#1133](https://github.com/elanthia-online/lich-5/issues/1133)) ([a809a26](https://github.com/elanthia-online/lich-5/commit/a809a26cb9694fa699855dd91de6888aa906c514))
* **all:** fix multiple custom entries, improvements to yaml save ([#1134](https://github.com/elanthia-online/lich-5/issues/1134)) ([86e69a3](https://github.com/elanthia-online/lich-5/commit/86e69a353ca323cc922fc06abddca3b61f62c0ff))
* **all:** login_tab_utils.rb expand helper text show Warlock ([#1135](https://github.com/elanthia-online/lich-5/issues/1135)) ([1b43e0d](https://github.com/elanthia-online/lich-5/commit/1b43e0d12b5afa88207ac017b03d790519c260d3))
* **all:** reduce minimum GUI window footprint for non-tabbed view ([#1138](https://github.com/elanthia-online/lich-5/issues/1138)) ([79b18ed](https://github.com/elanthia-online/lich-5/commit/79b18ed2d70d5ae56bd01477ec859acb4508e220))
* **all:** remove double save in YAML to preserve yaml.bak integrity ([#1139](https://github.com/elanthia-online/lich-5/issues/1139)) ([0c26110](https://github.com/elanthia-online/lich-5/commit/0c2611081c37a4167a5a729d7da1b1b34e5aa96f))
* **all:** remove password parameter from debug logging in all cases ([#1137](https://github.com/elanthia-online/lich-5/issues/1137)) ([fe21beb](https://github.com/elanthia-online/lich-5/commit/fe21beb7bdd8ddaa8b7c7ec6254165587bbc2162))
* **all:** update CLI for YAML security signature, add auto-convert fo… ([#1136](https://github.com/elanthia-online/lich-5/issues/1136)) ([b1c690a](https://github.com/elanthia-online/lich-5/commit/b1c690af39b2ac045b8413a3f83b57defa264b70))
* **all:** util.rb only show gem installing debug messaging if gem mis… ([#1131](https://github.com/elanthia-online/lich-5/issues/1131)) ([dd55334](https://github.com/elanthia-online/lich-5/commit/dd55334351715dda9feea214ed91bf59563ef754))
* **gs:** stash.rb additional improvements ([#1132](https://github.com/elanthia-online/lich-5/issues/1132)) ([8a8d906](https://github.com/elanthia-online/lich-5/commit/8a8d906a4da56e2719789e0679e70bb88bae45b4))

## [5.13.4](https://github.com/elanthia-online/lich-5/compare/v5.13.3...v5.13.4) (2026-01-14)


### Bug Fixes

* **all:** add window size / position saves to login GUI ([#1128](https://github.com/elanthia-online/lich-5/issues/1128)) ([4a22a1e](https://github.com/elanthia-online/lich-5/commit/4a22a1eb88a9a754af857711263d0174682e6ae9))
* **all:** force system gem install if RubyGems fails ([#1126](https://github.com/elanthia-online/lich-5/issues/1126)) ([4b43170](https://github.com/elanthia-online/lich-5/commit/4b431701718143f339670924dd52599f9a9dea2c))
* **all:** gui_login prevent destroying window if already destroyed ([#1127](https://github.com/elanthia-online/lich-5/issues/1127)) ([3dd8808](https://github.com/elanthia-online/lich-5/commit/3dd880865cc3d9713ffda0e2f8a1218ca5833b7b))
* **all:** non tabbed saved entries in reduced button / font size (not… ([#1129](https://github.com/elanthia-online/lich-5/issues/1129)) ([2ec9f0b](https://github.com/elanthia-online/lich-5/commit/2ec9f0b5b7e507df493657f98f1f1eeaf7e608cb))

## [5.13.3](https://github.com/elanthia-online/lich-5/compare/v5.13.2...v5.13.3) (2026-01-14)


### Bug Fixes

* **all:** account manager sorting GUI fix ([#1123](https://github.com/elanthia-online/lich-5/issues/1123)) ([4457f4b](https://github.com/elanthia-online/lich-5/commit/4457f4b2b509751a4dd25489f957c1fb0ecfecf4))

## [5.13.2](https://github.com/elanthia-online/lich-5/compare/v5.13.1...v5.13.2) (2026-01-14)


### Bug Fixes

* **all:** install_gem_requirements update available gems after install ([#1120](https://github.com/elanthia-online/lich-5/issues/1120)) ([782b00b](https://github.com/elanthia-online/lich-5/commit/782b00bcabb014558340fd006df16d4dea765742))

## [5.13.1](https://github.com/elanthia-online/lich-5/compare/v5.13.0...v5.13.1) (2026-01-14)


### Bug Fixes

* **all:** password_cipher.rb upcase account_name for key ([#1118](https://github.com/elanthia-online/lich-5/issues/1118)) ([e4d41dc](https://github.com/elanthia-online/lich-5/commit/e4d41dc9e15d4bd0effd4b520d8a3dfc0479eb0d))
* **dr:** validator.rb change sleep to should_sleep named param ([#1116](https://github.com/elanthia-online/lich-5/issues/1116)) ([58e9168](https://github.com/elanthia-online/lich-5/commit/58e9168bde5c36f91f683a5e7cb305320cc7fc05))
* **gs:** add base stats capture from 'info full' command ([#1115](https://github.com/elanthia-online/lich-5/issues/1115)) ([1086093](https://github.com/elanthia-online/lich-5/commit/1086093608914555f664f0eea462c3881ab2419e))

## [5.13.0](https://github.com/elanthia-online/lich-5/compare/v5.12.12...v5.13.0) (2026-01-13)


### Features

* **all:** add simplified DB maintenance ([#991](https://github.com/elanthia-online/lich-5/issues/991)) ([894f50d](https://github.com/elanthia-online/lich-5/commit/894f50d451683a53d3eebc059aa8b5a8be7ac4ae))
* **all:** Login modernization and refactor to yaml ([#1063](https://github.com/elanthia-online/lich-5/issues/1063)) ([dda2bb6](https://github.com/elanthia-online/lich-5/commit/dda2bb60eacf1b6e03ae0d6478d1d56fc4593cc1))
* **all:** Refocus Frontend ([#960](https://github.com/elanthia-online/lich-5/issues/960)) ([72222d1](https://github.com/elanthia-online/lich-5/commit/72222d1dd954b441da05717407823dfa45563872))
* **all:** Ruby Memory Releaser module ([#1066](https://github.com/elanthia-online/lich-5/issues/1066)) ([038eef2](https://github.com/elanthia-online/lich-5/commit/038eef21485e637a954acc355a34b2f0c502778b))
* **all:** socket configurator to better guard TCPSocket ([#976](https://github.com/elanthia-online/lich-5/issues/976)) ([f35034c](https://github.com/elanthia-online/lich-5/commit/f35034ca69cddf4d0268b8f19fc5b76cc53a279a))
* **all:** TextStripper module support for XML, HTML, Markdown ([#1055](https://github.com/elanthia-online/lich-5/issues/1055)) ([7dc09b3](https://github.com/elanthia-online/lich-5/commit/7dc09b3e3c3d9c3d229d68f5ea070d2a195b76ee))
* **dr:** Add GameObj.inv support for DR items ([#1080](https://github.com/elanthia-online/lich-5/issues/1080)) ([c521917](https://github.com/elanthia-online/lich-5/commit/c521917ac2a6d11296a0baa74ef4f17053e84f60))
* **dr:** DRCS allow custom adjective for summoned weapons ([#1088](https://github.com/elanthia-online/lich-5/issues/1088)) ([2790d8c](https://github.com/elanthia-online/lich-5/commit/2790d8c2dbc1001306d0f3711af2ae5e5800feb2))
* **dr:** DRParser support for new exp window xml stream elements (rested exp, tdps, favors) ([#1104](https://github.com/elanthia-online/lich-5/issues/1104)) ([ba6a1cf](https://github.com/elanthia-online/lich-5/commit/ba6a1cf7ba2d45f496232290d25df4089bfd4be8))
* **dr:** support meta:trashcan tag for DRCI.dispose_trash ([#966](https://github.com/elanthia-online/lich-5/issues/966)) ([d6a08ed](https://github.com/elanthia-online/lich-5/commit/d6a08ed730206750e9c978a5763476a842644874))
* **gs:** Add Armaments (Weapon, Armor, and Shield) Module ([#911](https://github.com/elanthia-online/lich-5/issues/911)) ([4dd3d40](https://github.com/elanthia-online/lich-5/commit/4dd3d404e94d5da1a54267dc63d900a7d225cdb6))
* **gs:** add creature module, including Hinterwilds creatures ([#1002](https://github.com/elanthia-online/lich-5/issues/1002)) ([ff65c1e](https://github.com/elanthia-online/lich-5/commit/ff65c1eb744bd4a950ad1bb741b42c7261dbcc9c))
* **gs:** add Injured class for checking ability to perform actions ([#1035](https://github.com/elanthia-online/lich-5/issues/1035)) ([e97a74d](https://github.com/elanthia-online/lich-5/commit/e97a74dac26c780b7d5fadff06e0064d79559b0d))
* **gs:** Creature module combat tracking ([#1003](https://github.com/elanthia-online/lich-5/issues/1003)) ([452a34a](https://github.com/elanthia-online/lich-5/commit/452a34ae90b944e993fa4fe147f3301481753529))
* **gs:** track time of last total_experience record ([#1030](https://github.com/elanthia-online/lich-5/issues/1030)) ([e9b31b7](https://github.com/elanthia-online/lich-5/commit/e9b31b7a5413a62a99aeaae4edcd700a6d8abe22))


### Bug Fixes

* **all:** [lib][global-defs] - move update ([#1079](https://github.com/elanthia-online/lich-5/issues/1079)) ([a5b69ae](https://github.com/elanthia-online/lich-5/commit/a5b69aeefda773d8ff745978cbe5c62feaac79b2))
* **all:** change Hash[] pair key conversion to use to_h for Ruby 4.0 ([#1108](https://github.com/elanthia-online/lich-5/issues/1108)) ([3af9467](https://github.com/elanthia-online/lich-5/commit/3af9467d3261ee172d31f4f4b8537f00e3be01fc))
* **all:** ensure proxy path is set for non-destructive array write-th… ([#1073](https://github.com/elanthia-online/lich-5/issues/1073)) ([546fa6b](https://github.com/elanthia-online/lich-5/commit/546fa6b9f54bdb0018c32a4e3f236f3fd577a870))
* **all:** GameObj force new objects ID to be string ([#1087](https://github.com/elanthia-online/lich-5/issues/1087)) ([2c467b8](https://github.com/elanthia-online/lich-5/commit/2c467b8b40a98cffc5609e8c056936ef2c681bb1))
* **all:** map dijkstra optimization ([#1061](https://github.com/elanthia-online/lich-5/issues/1061)) ([782df48](https://github.com/elanthia-online/lich-5/commit/782df481960e0dea30d392144f044a14a0d4c249))
* **all:** move gui-login.rb to Ruby standard gui_login.rb ([#1111](https://github.com/elanthia-online/lich-5/issues/1111)) ([47abb8f](https://github.com/elanthia-online/lich-5/commit/47abb8ff8817d2e4f1528647af0b1020cfee21c3))
* **all:** update location for currency and move game-loader.rb to Ruby standard gameloader.rb ([#1112](https://github.com/elanthia-online/lich-5/issues/1112)) ([39bbb60](https://github.com/elanthia-online/lich-5/commit/39bbb6094f16380d1e4ecd6c080d6199faef170d))
* **all:** update.rb keep script/data file incase of error on update ([#1070](https://github.com/elanthia-online/lich-5/issues/1070)) ([2f09881](https://github.com/elanthia-online/lich-5/commit/2f09881dd7df27c84abb07c1daff6fbdab04d087))
* **all:** xmlparser.rb gate GSL exits sending behind [@send](https://github.com/send)_fake_tags ([#1103](https://github.com/elanthia-online/lich-5/issues/1103)) ([053319d](https://github.com/elanthia-online/lich-5/commit/053319d883c0c3dec0ccebf2978c19f9dc7ba3b1))
* **dr:** DRCA allow custom spell prep messaging ([#1089](https://github.com/elanthia-online/lich-5/issues/1089)) ([42f5025](https://github.com/elanthia-online/lich-5/commit/42f502575a7a45abcad76aab41b2ef133712e586))
* **dr:** equipmanager.rb support for custom messaging in forester's longbow ([#1105](https://github.com/elanthia-online/lich-5/issues/1105)) ([557fab5](https://github.com/elanthia-online/lich-5/commit/557fab5f02e49008cce3ad71b1c4bb2d2eaa169a))
* **dr:** Fix exp mods parsing for DR ([#1102](https://github.com/elanthia-online/lich-5/issues/1102)) ([dbb50ed](https://github.com/elanthia-online/lich-5/commit/dbb50ed6bff5aa7e3f46e44ed08d660cee09591a))
* **dr:** Fix hang in equipment manager when game doesn't respond to commands ([#1110](https://github.com/elanthia-online/lich-5/issues/1110)) ([34c394a](https://github.com/elanthia-online/lich-5/commit/34c394abbe04baa8cf1546e6005d5fb81280a90f))
* **dr:** Update Slackbot error handling, and lnet management ([#1091](https://github.com/elanthia-online/lich-5/issues/1091)) ([f729c69](https://github.com/elanthia-online/lich-5/commit/f729c690fb1221b0e39ff6ed309a8e6c5427751a))
* **gs:** Bounty parser.rb FWI guard regex update ([#1096](https://github.com/elanthia-online/lich-5/issues/1096)) ([036a2c5](https://github.com/elanthia-online/lich-5/commit/036a2c5d1090e9806deb4c1181abcdfba6ed591e))
* **gs:** cman.rb add hamstring regex for already lying down target ([#1090](https://github.com/elanthia-online/lich-5/issues/1090)) ([79e2b91](https://github.com/elanthia-online/lich-5/commit/79e2b91a9932ea10c916fca126d0d1a67ba9f6b8))
* **gs:** cman.rb hamstring regex update when can't perform on target ([#1092](https://github.com/elanthia-online/lich-5/issues/1092)) ([966aa78](https://github.com/elanthia-online/lich-5/commit/966aa78bd33ba8af9a3744e13e46fa6b113f4917))
* **gs:** currency.rb track gold ([#1109](https://github.com/elanthia-online/lich-5/issues/1109)) ([f51c351](https://github.com/elanthia-online/lich-5/commit/f51c35145d7289964f437b084652ab7110222042))
* **gs:** Infomon additional CHE resign regex ([#1067](https://github.com/elanthia-online/lich-5/issues/1067)) ([94108ef](https://github.com/elanthia-online/lich-5/commit/94108ef5ecb19ea86eafd711d6fb33ef5f3f2f15))
* **gs:** Resource tracking for sorcerer shadow essence ([#1085](https://github.com/elanthia-online/lich-5/issues/1085)) ([7730550](https://github.com/elanthia-online/lich-5/commit/7730550fd05b6e403d6fe0bf3c23dd68dc093d88))

## [5.12.12](https://github.com/elanthia-online/lich-5/compare/v5.12.11...v5.12.12) (2025-11-09)


### Bug Fixes

* **all:** Update module strip markdown comments ([#1056](https://github.com/elanthia-online/lich-5/issues/1056)) ([44693ba](https://github.com/elanthia-online/lich-5/commit/44693ba017a076ca65d572d86dd0fca47076c659))
* **all:** Vars/UserVars module fixes and corrections ([#1057](https://github.com/elanthia-online/lich-5/issues/1057)) ([7338ef1](https://github.com/elanthia-online/lich-5/commit/7338ef189ac03289daeb72fddb3ae7a22a2ed4ba))
* **gs:** Infomon parse fix for singular currency ([#1051](https://github.com/elanthia-online/lich-5/issues/1051)) ([eea0ea3](https://github.com/elanthia-online/lich-5/commit/eea0ea3e45dcfeb85a19721fdd39eb85862125c1))


### Documentation

* **gs:** Group API YARD additions ([#1048](https://github.com/elanthia-online/lich-5/issues/1048)) ([e4a611f](https://github.com/elanthia-online/lich-5/commit/e4a611f137eb05b4c0a8394dc07563d5141ecc04))

## [5.12.11](https://github.com/elanthia-online/lich-5/compare/v5.12.10...v5.12.11) (2025-10-31)


### Bug Fixes

* **dr:** add bput match for system updates preventing actions ([#1034](https://github.com/elanthia-online/lich-5/issues/1034)) ([5df10f1](https://github.com/elanthia-online/lich-5/commit/5df10f1f8d75598bfea52caf2467e9bad92f7041))
* **dr:** drdefs.rb npc parsing ([#1038](https://github.com/elanthia-online/lich-5/issues/1038)) ([328c2b2](https://github.com/elanthia-online/lich-5/commit/328c2b29fd8f7d8efb017a55086ded77d30ac4b9))
* **dr:** Fix container reference in get_item_from_eddy_portal method ([#1039](https://github.com/elanthia-online/lich-5/issues/1039)) ([20a3f09](https://github.com/elanthia-online/lich-5/commit/20a3f093925616d8ebd133e04847ae1eea817692))
* **gs:** bounty location regex needs to match "under" ([#1037](https://github.com/elanthia-online/lich-5/issues/1037)) ([6358ba3](https://github.com/elanthia-online/lich-5/commit/6358ba305e8c9cd5acb8f0340069f2812e7cc648))

## [5.12.10](https://github.com/elanthia-online/lich-5/compare/v5.12.9...v5.12.10) (2025-10-18)


### Bug Fixes

* **all:** games.rb catch additional error for nested single/double qu… ([#1031](https://github.com/elanthia-online/lich-5/issues/1031)) ([7e572cf](https://github.com/elanthia-online/lich-5/commit/7e572cfbb8a8682d022ced5fd2ccce829be74518))
* **dr:** change keys for DR_SKILLS_DATA[:guild_skill_aliases] to be strings instead of symbols ([#1032](https://github.com/elanthia-online/lich-5/issues/1032)) ([1fc7510](https://github.com/elanthia-online/lich-5/commit/1fc75105ea378b204503dd0538bcd153ccff2f38))
* **gs:** Bounty parser for SG npcs matching ([#1027](https://github.com/elanthia-online/lich-5/issues/1027)) ([f4e993f](https://github.com/elanthia-online/lich-5/commit/f4e993f6299b595d0dd713939cc4093daa0c87a4))
* **gs:** match READY/STOW items with a/an/some inside the link ([#1026](https://github.com/elanthia-online/lich-5/issues/1026)) ([e57561a](https://github.com/elanthia-online/lich-5/commit/e57561a611d1d07c974e4255b461be60c09d98fd))

## [5.12.9](https://github.com/elanthia-online/lich-5/compare/v5.12.8...v5.12.9) (2025-10-03)


### Bug Fixes

* **gs:** StowList/ReadyList reset bug if non-default keys added ([#1019](https://github.com/elanthia-online/lich-5/issues/1019)) ([c97d86d](https://github.com/elanthia-online/lich-5/commit/c97d86d65664e5defc252f7687fe6d918c54b4c7))

## [5.12.8](https://github.com/elanthia-online/lich-5/compare/lich-5-v5.12.7...lich-5/v5.12.8) (2025-09-28)


### Bug Fixes

* **all:** script.rb show custom at script exit as well ([#993](https://github.com/elanthia-online/lich-5/issues/993)) ([dfe92dd](https://github.com/elanthia-online/lich-5/commit/dfe92ddbc8a20a4b51e98c048bdd81379ff4e425))
* **all:** Updated update.rb for single trunk and release please ([#1001](https://github.com/elanthia-online/lich-5/issues/1001)) ([7840b3d](https://github.com/elanthia-online/lich-5/commit/7840b3d7d4e3e19a1c6bb226fb614f737471a41c))
