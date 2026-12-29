# atm10-autocraft

Autocrafter do AE2 na komputerze z ComputerCraft, zrobiony pod All the Mods 10 (Minecraft 1.21.1, NeoForge).
Pilnuje, żeby w sieci ME było tyle przedmiotów, ile ustawisz, dzieli duże zlecenia na kilka CPU
i sam koduje brakujące wzory.

Jest też **Legion OS**: pulpit z oknami na monitorze dotykowym, z filmami z Jellyfina ([opis](#legion-os)).

## Wersje

| Wersja | Co wgrać na komputer |
|---|---|
| Terminal | `computer/autocraft.lua` |
| Monitor dotykowy, do 256 px na blok (Legion Peripherals) | `computer/autocraft.lua`, `computer/panel.lua`, czcionki, ikony z `tools/icons.py` |
| Monitor dotykowy, 64 px na blok (zwykłe Tom's Peripherals) | to samo plus `computer/panel64.lua`, ikony z `tools/icons64.py` |

`autocraft.lua` sam wczytuje `/panel.lua`, jeśli plik istnieje. Terminal działa wtedy dalej obok monitora.
Gdy GPU pozwala tylko na 64 px na blok, `panel.lua` sam przełącza się na `/panel64.lua`, jeśli ten plik istnieje.
Zakładka Craft (jednorazowe zlecenia), ikony i własny próg dla reguły są tylko na monitorze.

## Czego potrzebuje

- CC: Tweaked, Applied Energistics 2, Advanced Peripherals (ME Bridge)
- do kodowania wzorów: KubeJS, JEI i AE2 JEI Integration
- do wersji na monitor: Tom's Peripherals albo jego fork Legion Peripherals; klawiatura z tego moda też działa

## Instalacja

1. Postaw ME Bridge obok komputera i podłącz go do sieci ME.
2. Skopiuj pliki z `computer/` do głównego folderu komputera:
   `saves/<świat>/computercraft/computer/<ID>/`. ID pokazuje polecenie `id`.
3. Skopiuj `kubejs/` do folderu gry.
4. **W `kubejs/server_scripts/scplegion/pattern_encoder.js` ustaw na górze `COMPUTER` (ID komputera)
   i nazwę świata w `DIR`.** Teraz jest tam komputer 3 i świat `atm 10x12`.
5. Uruchom grę od nowa (jest skrypt startowy KubeJS), a na komputerze wpisz `autocraft`.
   Żeby startował sam, zrób `startup.lua` z linią `shell.run("/autocraft.lua")`.

Bez KubeJS pilnowanie zapasów działa, ale wzory trzeba kodować ręcznie.

### Monitor

GPU musi dotykać **lewego dolnego** bloku monitora. Zwykłe Tom's Peripherals daje najwyżej 64 px na blok.
Fork [Legion Peripherals](https://github.com/SCPLEGION/Legion-Peripherals) ma to w `config/legion_peripherals-server.toml`: ustaw `maxMonitorResolution = 256`.
`A-` i `A+` zmieniają wielkość tekstu.
Gdy działa `desktop.lua`, panel otwiera się w jego oknie.

Czcionki i ikony robi się na PC (Python 3, `numpy`, `pillow`). Ikon nie ma w repo, bo to tekstury z modów;
po dodaniu modów trzeba je zrobić od nowa.

```sh
python3 tools/fonts.py Inter-Medium.ttf Inter-Bold.ttf <folder komputera>/fonts
python3 tools/icons.py <folder gry> <minecraft-1.21.1-client.jar> <folder komputera>/icons
```

Czcionki są potrzebne nowemu panelowi, bez ikon też działa. Ikony zajmują około 46 MB. Pliki z `icons.py`
i `icons64.py` mają inny format, więc do `panel64.lua` użyj `icons64.py`.

## Legion OS

Pulpit na monitor dotykowy z Legion Peripherals: ikony, menu Start, pasek zadań, okna, klawiatura na ekranie.
Programy: Autocraft, Filmy, Terminal, Pliki, Notatnik, Kalkulator, System, Ustawienia.

1. Skopiuj `computer/desktop.lua` i folder `computer/desktop/` do głównego folderu komputera.
2. Zrób czcionki z czwartym plikiem, o stałej szerokości znaków, dla terminala i notatnika:
   `python3 tools/fonts.py Inter-Medium.ttf Inter-Bold.ttf <folder komputera>/fonts JetBrainsMono-Regular.ttf`
3. Uruchom `desktop`. Autocraft uruchom obok, w drugiej karcie (`bg /autocraft.lua`).

Dotknij paska tytułu, żeby chwycić okno, i dotknij jeszcze raz, żeby je postawić. `F1` otwiera menu, `F4` zamyka okno.
Własny program to plik w `desktop/apps/`; format jest opisany na górze `desktop.lua`.
Tapety robi `tools/walls.py`.

### Filmy z Jellyfina

Film przerabia na klatki JPEG i dźwięk `server/server.py` na komputerze, na którym działa Minecraft
(Python 3 i `ffmpeg`). Obraz ma do 1280x720 i 20 klatek na sekundę, bo mod wysyła monitor raz na tick.
Dźwięk wymaga głośnika podłączonego do komputera w grze. Napisy tylko tekstowe.

1. Obok `server.py` zrób `config.json`; `host` to adres tego PC w sieci domowej:
   `{"jellyfin": "http://<adres Jellyfina>:8096", "host": "<adres PC>", "port": 20280}`
2. Uruchom `python3 server.py`. Przy pierwszym starcie dopisze do `config.json` losowy `token`.
   Pod Linuksem może działać w tle: `server/atm10-desktop.service`.
3. W folderze komputera zrób `desktop.cfg`: `{ backend = "http://<adres PC>:20280", token = "<token>" }`
4. W `config/computercraft-server.toml` dodaj **przed** regułą `$private`:

   ```toml
   [[http.rules]]
   host = "<adres PC>"
   action = "allow"
   max_download = 16777216
   ```
5. Otwórz Filmy i wpisz pokazany kod w Jellyfinie: `http://<adres Jellyfina>:8096/web/#/quickconnect`

Serwer odpowiada tylko temu samemu PC i tylko z tokenem. **Nie wrzucaj nigdzie `config.json`, `login.json`
ani `desktop.cfg`**: są w nich klucze do serwera i do konta Jellyfin.

## Podział na CPU

- Brakująca ilość jest dzielona równo na wolne CPU; kilka CPU zostaje dla gracza (`f` w zakładce CPU).
- Składnik, który wraca po crafcie (np. Master Infusion Crystal), trzyma jedno zlecenie naraz. Skrypt puszcza
  więc tyle zleceń, ile jest wolnych kryształów, w kawałkach po około minutę.
- Zamienniki takiego składnika rozpoznaje po tagu z tego samego moda, bo ME Bridge ich nie podaje.

## Klawisze w terminalu

`Tab` zmienia zakładkę, `p` włącza i wyłącza całość.

| Zakładka | Klawisze |
|---|---|
| Reguly | `n` dodaj, `Enter` ile, `d` usuń, `spacja` wstrzymaj, `+`/`-` priorytet |
| Braki | `e` zakoduj wzór, `w` wybierz przepis, `a` samo kodowanie |
| CPU | `f` ile CPU zostawić wolnych, `b` największa partia |
| Rezerwa | `n` dodaj, `Enter` ile, `d` usuń; tych zapasów skrypt nie zużywa |
| Wzory | `n` szukaj, `Enter` wybierz, `←` wróć, `t` kto wybiera przepis, `s` zamienniki |

## Kodowanie wzorów (KubeJS)

- Koduje całe drzewo przepisu. To, czego nie da się zrobić, wypisuje jako rzeczy do dostarczenia ręcznie.
- Przepisy ze stołu trafiają do Pattern Providera przy Molecular Assemblerze, a przepisy maszyn do Providera
  przy pasującej maszynie. Działa też Provider nazwany tak jak maszyna.
- Zużywa puste wzory z sieci ME.
- Przepisy maszyn bierze z JEI, czyli z klienta gry. Skrypty są pisane pod świat jednoosobowy.

Kodowanie wzorów ze stołu jest sprawdzone w grze. Wzory **maszyn** były sprawdzone tylko na sucho.

## Test

```sh
cd computer && lua5.4 ../tests/autocraft.test.lua
```

Pulpit można uruchomić bez gry, z udawanym GPU i udawanym Jellyfinem. Zrzuty ekranu trafiają do `tests/desktop/out/`.

```sh
export FILES=<folder komputera z fonts/ i icons/> ROM=<folder lua/rom z CC: Tweaked>
tests/desktop/run.sh 5 3 steps1.lua           # okna, programy, filmy
PANEL=1 tests/desktop/run.sh 5 3 steps2.lua   # autocraft w oknie
PANEL=1 tests/desktop/run.sh 5 3 steps3.lua   # ktoś inny czyści pamięć GPU
cd tests/desktop && python3 test_server.py
```
