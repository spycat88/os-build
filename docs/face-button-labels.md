# Printed face-button letters per board

What each board's profile sets as `RETROFORGE_FACE_LABELS` (rootfs/overlay/usr/lib/retroforge/devices/,
default `xbox`), and why. Xbox = Y top, B right, A bottom, X left; Nintendo = X top, A right, B bottom,
Y left. Linux drivers report the buttons by position and OGUI's glyphs name them the Xbox way ("A" is
the bottom one), so the plugin's button prompts (button_layout.gd) swap A/B and X/Y glyphs when exactly
one holds: the Nintendo button layout is on, the board is printed `nintendo`. Boards with no letters or
another set count as `xbox`. tests/test-device-env.sh pins each board's value.

Read off product photos and renders (not page text), 2026-12-13. "Open" at the end lists what a photo
of a retail unit would still settle.

| product | board id(s) | style | conf. | source |
|---|---|---|---|---|
| AYN Odin 3 | cq8725s-ayn-odin3 | Nintendo | high | ayntec.com/products/ayn-odin-3 (all colour renders) |
| AYN Odin 3 Portal | cq8725s-ayn-odin3portal | Xbox | high | ayntec.com/products/odin3-portal |
| AYN Odin 2 | qcs8550-ayn-odin2 | Nintendo | high | droix.net/product/ayn-odin-2/ |
| AYN Odin 2 Mini | qcs8550-ayn-odin2mini | Xbox | med-high | retrohandhelds.gg Odin 2 Mini review (black unit only) |
| AYN Odin 2 Portal | qcs8550-ayn-odin2portal, -vtdr6130 | Xbox | high | ayntec.com/products/odin2-portal |
| AYN Thor | qcs8550-ayn-thor | Nintendo | high | ayntec.com/products/ayn-thor |
| AYN Thor Lite | sm8250-ayn-thorlite | Nintendo | medium | sold as a Thor variant, same image; no Lite photo |
| AYN Odin (orig.) M0/M2 | sdm845-ayn-odin-m0/-m2 | Nintendo | high | retrohandhelds.gg Odin base/pro/lite review |
| AYANEO Pocket ACE | qcs8550-ayaneo-pocketace | Nintendo | high | ayaneo.com/product/AYANEO-Pocket-ACE |
| AYANEO Pocket DMG | qcs8550-ayaneo-pocketdmg | Nintendo | high | ayaneo.com/product/AYANEO-Pocket-DMG (limited editions unreadable) |
| AYANEO Pocket DS | qcs8550-ayaneo-pocketds | Xbox | high | droix.net/product/ayaneo-pocket-ds/ |
| AYANEO Pocket EVO | qcs8550-ayaneo-pocketevo | Xbox | high | droix.net/product/ayaneo-pocket-evo/ |
| AYANEO Pocket S (black/white) | qcs8550-ayaneo-pockets1k, -pockets2k | Xbox | high | ayaneo.com/product/AYANEO-Pocket-S |
| AYANEO Pocket S Unmarked / Sakura / Retro Power | same | unmarked | high/low | same page ("unmarked buttons") |
| AYANEO Pocket S Mini | qcs8550-ayaneo-pocketsmini | Nintendo | med-high | ayaneo.com/product/AYANEO-Pocket-S-Mini |
| AYANEO Pocket Micro 2 | sm8250-ayaneo-pocket-micro2 | Nintendo | high | retrohandhelds.gg Pocket Micro 2 review |
| AYANEO Pocket S2 / S2 Pro | sm8650-ayaneo-ps2 | Xbox | high | androidauthority S2 Pro review; ayaneo.com Pocket S2 |
| Retroid Pocket 6 (both) | qcs8550-retroidpocket-rp6, -rp6-top-dpad | Nintendo | high | goretroid.com Retroid Pocket 6 |
| Retroid Pocket Nova | qcs8550-retroidpocket-rpnova | Nintendo | high | goretroid.com Retroid Pocket Nova |
| Retroid Pocket 5 | sm8250-retroidpocket-rp5, -rp5-visionox | Nintendo | high | goretroid.com Retroid Pocket 5 |
| Retroid Pocket Mini / V2 | sm8250-retroidpocket-rpmini, -rpminiv2 | Nintendo | high | retrohandhelds.gg Mini V2 second look |
| Retroid Pocket Flip 2 | sm8250-retroidpocket-flip2, -flip2-visionox | Nintendo | high | goretroid.com Retroid Pocket Flip 2 |
| Retroid Pocket Classic (4 buttons), rev Q | sm4450-retroid-pocket-classic, -revq | Nintendo | high | goretroid.com Retroid Pocket Classic |
| Retroid Pocket Classic 6, rev Q | sm4450-retroid-pocket-classic-6, -6-revq | other: 6 buttons, A B C / X Y Z rows | high | same page |
| Retroid Pocket Duo | sm7750-retroidpocket-duo | Nintendo | high | goretroid.com Retroid Pocket Duo |
| Retroid Pocket Duo Lite / Lite Plus | sm6125-retroidpocket-duo-lite, sm7750-retroidpocket-duo-lite-plus | Nintendo | high | goretroid.com Retroid Pocket Duo Lite |
| Anbernic RG 47G1 | sm4450-anbernic-rg47g1 | Nintendo | high | B is the bottom button: pressed on the unit, 2026-12-29 |
| Anbernic RG 55G1 | sm4450-anbernic-rg55g1 | Nintendo | high | anbernic.com/products/rg-55g1 |
| Anbernic RG DDS | sm7675-anbernic-rg-dds | Nintendo | high | shop picture of the white unit, 2026-12-23; buttons pressed on a unit |
| MANGMI Air X (MQ65/66/66B) | sm6115-mangmi-air-x-* | Nintendo | high (per-MQ low) | droix.net/product/mangmi-air-x/ |
| MANGMI Air Y | sm6115-mangmi-air-y | Nintendo | medium | official teaser render only |
| MANGMI Air Y Pro | sm8250-mangmi-air-y-pro | Nintendo | medium | official teaser render only |
| MANGMI Pocket Max (+ modules) | sm8250-mangmi-pocket-max | Xbox | high | droix.net Pocket Max + modules |
| KONKR Pocket FIT | sm8650-konkr-pf | Xbox | high | droix.net/product/konkr-pocket-fit/ |
| KONKR Pocket FIT Elite | sm8750-konkr-pf-elite | Xbox | high | photos of a unit, 2027-01-01 |

Open: Pocket S special editions (real photos), Pocket DMG limited editions, Odin 2 Mini other
colours / retail units, Thor Lite own photo, Air X per-MQ, Air Y / Y Pro retail photos, Pocket S Mini black unit.

# The menu buttons per board

The rule on every board: Home opens the main menu (Guide), Back the quick bar (QuickAccess). On the RG DDS the
house is the quick bar and R the main menu, chosen on the device 2026-12-27. Pressed and confirmed on the MANGMI
Pocket Max, 2026-12-29. On the RG 47G1 the one Home/Back key is Guide and the other menu key the quick bar,
pressed on the unit 2026-12-29. On the KONKR Pocket FIT Elite the four squares are the main menu and the
screen with an arrow the quick bar, confirmed on the unit 2027-01-01; "=" is the on-screen keyboard and K
QuickAccess2, which no prompt shows (InputPlumber's konkr3 map).

Prompts use one plain icon set (the plugin's button_icons.gd, drawn by make-buttons.py). While the board's own
pad is in use, its menu buttons look as they do on it: `RETROFORGE_BUTTON_ICONS` in its profile, icons `dev_*`
in plugin/buttons/. A profile names a button only where a photo shows it and its button map settles what it
does; the rest keep the plain icon. Printed on the boards, from product photos, 2026-12-29:

| boards | Home | Back | Start | Select | others |
|---|---|---|---|---|---|
| MANGMI Pocket Max, Air X | home | dev_back | start | dev_screen | |
| MANGMI Air Y, Air Y Pro | | | dev_st_caption | dev_se_caption | dev_m, the only menu button |
| Retroid Pocket 5, 6, Nova, Duo, Duo Lite, Duo Lite+ (1) | home | dev_back | start | dev_square | |
| AYN Odin 2, Thor, Thor Lite (1) | home | dev_back | dev_start_line | dev_square_line | |
| Retroid Pocket Mini, Mini V2 (1) | home | dev_back_square | start | dev_square | |
| AYN Odin 2 Mini, Odin 2 Portal, Odin 3, Odin 3 Portal | home | dev_back_square | dev_start_line | dev_square_line | |
| Retroid Pocket Flip 2 | home | | start | dev_square | |
| Retroid Pocket Classic, Classic 6 | nothing printed | | | | |
| AYN Odin | home | | dev_start | dev_select | |
| Anbernic RG DDS | home | | dev_st | dev_se | dev_r, dev_ai, dev_dual_screen |
| Anbernic RG 47G1 | dev_home_back, one key | | dev_start | dev_select | |
| Anbernic RG 55G1 | dev_home_back, one key | | dev_menu_lines | dev_windows | dev_r |
| AYANEO Pocket S, S2, S Mini, EVO, DS | | | dev_menu_lines | dev_windows | dev_aya, dev_equals; S2 dev_quad; EVO quickaccess; DS dev_screens, quickaccess, dev_list |
| AYANEO Pocket ACE, MICRO 2 | | | dev_st_key | dev_se_key | dev_aya, dev_equals; ACE dev_quad, dev_turbo |
| AYANEO Pocket DMG | | | dev_st_caption | dev_se_caption | dev_aya |
| KONKR Pocket FIT Elite | | | dev_menu_lines | dev_windows | dev_quad (main menu), dev_screen_arrow (quick bar), dev_equals (keyboard), dev_k |
| KONKR Pocket FIT (1) | | | dev_menu_lines | dev_windows | dev_k, dev_equals, dev_quad, dev_screen_arrow |

(1) No clear photo of its own: taken from its sibling. So are the Visionox and Rev Q variants.

Open, for a press on a unit: which key sends F10 (Guide) and which Back on the RG 55G1; whether the
MICRO 2's Home key (KEY_PROG1 in its map) is the one printed "=", as no house is on it; whether the Air Y and
Air Y Pro have a Back key, which their devicetrees declare; the FIT Elite's Right-C2 and mode switch.
