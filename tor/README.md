# Moonbum – Tors utgave av VoidLink

Grenen `tor` er Tors egne endringer oppå VoidLink (grenen `Integration` i hovedprosjektet TrueZhuangJia/VoidLink-previously-moonlight-zwm).

## Slik henter vi oppdateringer fra VoidLink
1. Hent `Integration` fra hovedprosjektet (git: github.com/TrueZhuangJia/moonlight-ios-NativeMultiTouchPassthrough – det nye navnet svarer ikke, 22.12.2026) og flett den inn i `tor`.
2. Løs eventuelle konflikter (hold Tors endringer små, så blir det få).
3. Pek `voidlink-ios/KILDE` i repoet torsparhell/kal-pdabl66y til den nye committen. Da bygges appen og sendes til TestFlight.

## Bygging
Appen bygges fra repoet kal-pdabl66y (workflow `voidlink-ios.yml`), på GitHubs maskiner – aldri på Tors MacBook, fordi koden kommer utenfra.
Bundle-ID: `no.sparhell.moonbum`, navn på hjemskjermen: «Moonbum».

## Endringer
- **Ett sveip for å bytte app:** bare venstre og høyre kant krever dobbeltsveip (der VoidLinks egne sveip ligger). Sveip opp fra bunnen virker som i andre apper. (`VoidLink/ViewControllers/StreamFrameViewController.m`)
- **Tåler dårlig nett lenger:** strømmen venter opptil 45 sekunder (før 10) før den gir opp. Ligger som oppdatering av undermodulen i `tor/patches/`, som byggejobben legger på. Sunshine på PC-en må også vente lenger: Sunshine → Configuration → Advanced → «Ping Timeout» = 45000.

- **Fast retning per skjerm (iPhone Duo):** indre skjerm alltid liggende, ytre skjerm alltid stående. Snur seg aldri ved vipping. (`AppDelegate.m`, `SceneDelegate.m`)
- **Bare Native Touch:** alle profiler bruker Native Touch, og de andre styringene kan ikke velges. (`OSCProfile.m`, `SettingsSwiftUI.swift`)
- **Alltid liggende oppløsning:** ber aldri om stående oppløsning, så PiP blir bredt og uten svarte felt. (`MainFrameViewController.m`)
- **Zoom-knapp (som i Moonlight):** fast knapp øverst til høyre. Hver strøm starter innzoomet, og valget huskes når du bytter app og kommer tilbake (VoidLink setter bildet til 1×, Moonbum zoomer inn igjen). Zoom = 2×, men på stående skjerm (ytre skjerm) så mye at bildet fyller hele høyden – ingen svarte felt. Bildet følger den ekte pekeren (meldt fra `NativeTouchPointer.m`): det flyttes like langt som pekeren, og pekeren holdes alltid minst 12 % fra kanten av det synlige. Fingerdraget brukes bare hvis pekeren ikke meldes. Går via VoidLinks egen forstørrelse (`moonbumRestoreMagnifier`). (`VoidLink/Input/MoonbumZoom.swift`, krok i `StreamFrameViewController.h/.m` og `NativeTouchPointer.m`)

- **Variabel bitrate:** senker bitraten mens strømmen går når nettet blir dårlig (tapte bilder eller økende ping), og øker den sakte igjen opp til bitraten i innstillingene. Bildet fryser ikke. Krever **Vibepollo 1.18 eller nyere** på PC-en (endepunktene `/api/abr/capabilities` og `/bitrate`); mot vanlig Sunshine gjør den ingenting. I Vibepollo må telefonen ha tillatelsen «View stream» (Client Management). Gulv 0,5 Mbit/s. Melder VoidLink «dårlig forbindelse», kuttes bitraten rett til 0,5 Mbit/s, og meldingen øverst viser «Dårlig forbindelse – bitrate kuttet til 0,5 Mbit/s» (eller hvorfor den ikke kunne senkes). Senere endringer vises kort øverst til venstre («Bitrate 1,2 Mbit/s»). (`VoidLink/Stream/MoonbumBitrate.h/.m`, krok i `StreamManager.m` og `StreamFrameViewController.m`)

- **Knappene fra profilen:** høyreklikk-knappen («MouseR», M_RIGHT) legges alltid nede til høyre, og hjulet («Wheel») skjules. (`MoonbumZoom.swift`, `arrangeWidgets`)

- **Egen startskjerm (17.12.2026):** i stedet for VoidLinks store maskinkort: PC-meny øverst (velg, skjul eller vis maskiner; Laptop er skjult), oppløsning som fire valg (Skjerm / 16:10 / 16:9 / Stående), bildefrekvens i meny, eget bitrate-tak for wifi og mobildata (velges ut fra nettet når strømmen starter), «Senk ved dårlig nett», «Start innzoomet», og stor Start-knapp nederst. Valgene her overstyrer VoidLinks egne innstillinger. USB, Legg til maskin, Hjelp og Programmer ligger i prikk-menyen. (`VoidLink/ViewControllers/MoonbumHome.swift`, kroker i `MainFrameViewController.m`, `MoonbumZoom.swift` og `MoonbumBitrate.m`)

- **Løft-knapp (18.12.2026):** under zoom-knappen. Legger bildet helt øverst, så det svarte feltet under blir ledig styreflate (som omvendt reachability). Endrer aldri zoomen, og virker både innzoomet og uten zoom (rettet 23.12.2026, 0.1.24: bildet går helt til toppen). Huskes. (`MoonbumZoom.swift`)
- **Knipe-zoom (18.12.2026):** to fingre zoomer gradvis mellom 1× og 4×, dempet (mye knip gir lite zoom). Zoom-knappen går tilbake til siste knip. (`MoonbumZoom.swift`)

- **Feilrettinger 22.12.2026 (0.1.22, ikke prøvd på telefonen):** bildet følger pekeren også når VoidLink har lagt inn zoomen fra profilen; «Start innzoomet» av blir fulgt; knip helt ut ødelegger ikke zoom-knappen; bitraten blir ikke stående på 0,5 Mbit/s når svaret fra PC-en går tapt; 120 fps vises som 120 selv om VoidLinks egen innstilling er lavere; startskjermen virker etter at iOS har laget vinduet på nytt. Fra VoidLink: strømmen kommer tilbake etter bakgrunn med «Legacy»/«Off» (6c89154c), krasj med penn (b0964a66). Fra Moonlight: `tor/patches/02-feilrettinger-fra-moonlight.patch`.

- **Bildet følger museflaten (0.1.23, 22.12.2026, ikke prøvd på telefonen):** museflaten («MOUSEPAD») i profilen sender relative musebevegelser utenom `NativeTouchPointer`. Bildet fulgte da fingeren med fast faktor 1,5, mens PC-en flyttet pekeren lenger. Nå flyttes bildet like langt som det som ble sendt (`MoonbumZoom.mouseSent`). Første bevegelse i hver strøm legger pekeren midt i det synlige, fordi PC-en ikke forteller hvor den er. Krever at museakselerasjonen i Windows er av: `visning/musaks/` i kal-pdabl66y.
- **Vern mot ødelagte pakker (0.1.23):** `tor/patches/03`–`06`, fra moonlight-common-c. Hver fil sier hva den gjør. Fjern dem når VoidLink har tatt dem inn selv.
- **Akselerasjon på indre skjerm (0.1.25, 23.12.2026, ikke prøvd på telefonen):** museakselerasjonen i Windows er av mens Moonbum er koblet til (`visning/musaks/`). På indre skjerm lager Moonbum den samme kurven selv, på ytre er den av. Byttes når du bretter. (`MoonbumAcceleration` i `MoonbumZoom.swift`, brukt i `OnScreenWidgetView.swift`)

## Ønskeliste (ikke laget ennå)
- PiP også med Metal.
- iPhone Duo: riktig oppløsning på begge skjermene, og halv skjerm i Split View.
- Koble til igjen automatisk etter brudd.
