# PDFs

**Stato:** Esperimento · fa parte di [Selfmade Utilities](https://github.com/bennhouse)

Lettore ed editor PDF nativo per macOS della suite **Selfmade Utilities**, ispirato all'architettura modulare di [PdfCraft](https://github.com/storytold/pdfcraft) (ArtCraft) e costruito secondo le **Linee guida estetica - Reeder**.

## Funzionalità principali

- **Lettura e modifica PDF:** vista continua, pagina singola o doppia pagina affiancata; ricerca testuale inline (`⌘F`); griglia visuale per riordinare pagine con drag-and-drop, ruotare, duplicare, eliminare e unire altri PDF; modifica metadati; cronologia Annulla / Ripristina (`⌘Z` / `⇧⌘Z`).
- **Evidenziatura e annotazioni (`⌘H`, `⌘T`, `⇧⌘T`):** evidenziazione multilinea standard PDF (`quadrilateralPoints`), sottolineatura, barrato ed evidenziatura ad area libera per PDF scansionati, in 5 toni "cartoncino"; inserimento di caselle di testo e note adesive; elenco annotazioni nella barra laterale con salto rapido e modifica commenti.
- **Compressione PDF (`⇧⌘K`):** profili pronti (Vettoriale bilanciata, Schermo e Web, Compatta per email, Dimensione minima, Personalizzata) con scelta tra compressione immagini via `QuartzFilter` (mantiene testo vettoriale selezionabile) o rasterizzazione pagine con controllo DPI, qualità JPEG, scala di grigi e anteprima peso prima/dopo in tempo reale.
- **Estrazione pagine (`⇧⌘E`):** estrazione tramite selezione visuale o intervalli (`1, 3-5, 8-10`, pari, dispari) in un unico nuovo PDF, un PDF per ogni pagina o blocchi da N pagine, con opzione per rimuovere le pagine estratte dal file originale.
- **Inserimento pagine con editor di testo (`⇧⌘N`):** piccolo editor di testo ricco integrato (stili, font, dimensioni, grassetto, corsivo, sottolineato, allineamento, elenchi puntati, colore testo, intestazione e numeri di pagina) con sfondi personalizzabili (bianco, carta calda, a righe, a quadretti), paginazione automatica multi-pagina, anteprima in tempo reale e salvataggio in testo vettoriale nitido.
- **Ridimensionamento pagine (`⇧⌘R`):** formati standard (A3, A4, A5, B5, US Letter, US Legal, 16:9, Quadrato), scala percentuale o misure personalizzate (`mm`, `cm`, `pt`, `in`), orientamento, 4 modalità di adattamento (Adatta, Riempi, Allunga, Cambia tela), margini aggiuntivi e rimappatura proporzionale delle annotazioni.

## Compilazione e installazione

```bash
chmod +x make_app.sh
./make_app.sh          # compila e crea ./PDFs.app
./make_app.sh install  # copia anche in /Applications/PDFs.app
```

## Test automatici

```bash
./PDFs.app/Contents/MacOS/PDFs --self-test
```
