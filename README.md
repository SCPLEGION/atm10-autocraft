# atm10-autocraft

Autocrafter do AE2 na komputerze z ComputerCraft, zrobiony pod All the Mods 10 (Minecraft 1.21.1, NeoForge).
Pilnuje, żeby w sieci ME było tyle przedmiotów, ile ustawisz, dzieli duże zlecenia na kilka CPU
i sam koduje brakujące wzory.

## Dwie wersje

| Wersja | Co wgrać na komputer |
|---|---|
| Terminal | `computer/autocraft.lua` |
| Monitor dotykowy (GPU z Tom's Peripherals) | `computer/autocraft.lua` i `computer/panel.lua` |

`autocraft.lua` sam wczytuje `/panel.lua`, jeśli plik istnieje. Terminal działa wtedy dalej obok monitora.
Zakładka Craft (jednorazowe zlecenia), ikony i własny próg dla reguły są tylko na monitorze.

## Czego potrzebuje

- CC: Tweaked, Applied Energistics 2, Advanced Peripherals (ME Bridge)
- do kodowania wzorów: KubeJS, JEI i AE2 JEI Integration
- do wersji na monitor: Tom's Peripherals; klawiatura z tego moda też działa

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

GPU musi dotykać **lewego dolnego** bloku monitora. Mod pozwala na najwyżej 64 px na blok, więc więcej
miejsca daje tylko większy monitor. `-` i `+` u góry zmieniają wielkość obrazu.

Ikon nie ma w repo, bo to tekstury z modów. Generuje się je z własnych plików gry
(Python 3, `numpy`, `pillow`); po dodaniu modów trzeba to powtórzyć:

```sh
python3 tools/icons.py <folder gry> <minecraft-1.21.1-client.jar> <folder komputera>/icons
```

Bez ikon panel też działa.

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
