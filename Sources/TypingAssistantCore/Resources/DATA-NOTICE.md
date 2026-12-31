# Where the data files in this folder come from

The third-party resources listed below have their own licences.
Pim's contributors wrote the spelling pairs in `thai-spelling.tsv` and `english-spelling.tsv` for this project.
Both files use the same Apache License 2.0 as Pim's code.

| File | What Pim uses it for | Licence |
| --- | --- | --- |
| `en_words.txt` | Recognizing English words and suggesting spelling corrections | CC BY-SA 4.0 |
| `layout-thai.lm` | Judging whether letters look like Thai | Not fully known. One source is very probably under CC BY-SA 3.0 |
| `layout-english.lm` | Judging whether letters look like English | Not known. The Thai source may be in it too |
| `LayoutEngine/engine.bin` | Finding text typed in the wrong keyboard language, in Auto and Suggest | CC BY-SA 4.0. `NOTICE.txt` in that folder names every source |
| `Langslip/` | Smart Fix | See `LICENSE.txt` and `NOTICE.md` in that folder |

## What you may do with them

- **`en_words.txt`:** you may use, change and share it, also commercially. Credit the source below, link its licence, say what you changed, and share your version of the list under the same licence.
- **The two `.lm` files:** Pim cannot promise that you may reuse or share them, because the record of the texts behind them no longer exists.
  You can replace them with files made from texts that you have the rights to. Put one document per line in `<folder>/th/*.txt` and `<folder>/en/*.txt`, then run the two commands at the top of `scripts/build-layout-model.swift` in the Pim repository.
  If the script reports 0 training runs, it found no text and the new file is useless. With other files Pim makes different decisions, and some of its tests may fail.

If you know more about where one of these files comes from, or if it contains your work, please [open an issue](https://github.com/earthknow1/Pim/issues).

## `en_words.txt`

- **Source:** [FrequencyWords](https://github.com/hermitdave/FrequencyWords) by Hermit Dave, file `content/2018/en/en_full.txt`. It was made from the subtitles in the [OpenSubtitles2018](https://opus.nlpl.eu/) collection.
- **Licence:** [Creative Commons Attribution-ShareAlike 4.0 International](https://creativecommons.org/licenses/by-sa/4.0/). The changed list here stays under it.
- **Changes:** the counts were removed and only entries written with the letters a to z were kept. The list ends after the first 88,918 of them. Pim then took out ten broken entries: `meher`, `methe`, `hink`, `meand`, `mewhat`, `mejust`, `meyou`, `melike`, `methat` and `shand`.
- **How we know:** these steps turn the source file into this file, with the same 88,908 words in the same order. This was checked on 25 December 2026. The history of Pim's earlier, private repository shows that the ten entries were taken out on 14 September 2026.

A credit you can copy:

> English word list from Pim, based on FrequencyWords by Hermit Dave (https://github.com/hermitdave/FrequencyWords), CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/). Changes: counts removed, only entries written with a to z, cut after 88,918 entries, ten broken entries taken out.

The list reached Pim through [RightType](https://github.com/k-affan-th/RightType), which does not name a source for it.
Earlier versions of Pim showed only RightType's MIT licence beside the list. That was wrong: `RightType-LICENSE.txt` does not cover this list.
That file is here because the list came through RightType. We know of no other work from RightType in Pim.

## The two `.lm` files

They hold statistics: how likely a letter is after up to three others, and how long the pieces of text were.
They do not hold the texts themselves.

The record of the final training texts no longer exists.
Working notes show that subtitle text was used at some point during development, and we do not know if any of it is in these two files.

### `layout-thai.lm`

One of its sources is very probably this one:

- **Source:** [VISTEC-TP-TH-2021](https://github.com/mrpeerat/OSKut/tree/main/VISTEC-TP-TH-2021), 49,997 Thai posts from Twitter, by the Vidyasirimedhi Institute of Science and Technology (VISTEC) and Chiang Mai University. It is described in Peerat Limkonchotiwat and others, "Handling Cross- and Out-of-Domain Samples in Thai Word Segmentation", Findings of ACL-IJCNLP 2021.
- **Licence:** [Creative Commons Attribution-ShareAlike 3.0](https://creativecommons.org/licenses/by-sa/3.0/). As far as it applies to this file, the file stays under it.
- **Changes:** the posts were turned into the statistics described above.
- **How sure we are:** very probable, not proven. The script that makes these files learns from eight tenths of its text and leaves two tenths out. This file knows every group of letters in 91.2% of 7,128 posts that the script would have learned from, but only in 68.8% of 1,809 posts that it would have left out. Three other kinds of Thai text showed no such gap. This was measured on 25 December 2026.
  We do not know why the first number is not 100%. Another collection that holds the same posts could give the same result.

Which other texts are in the file, and under which terms, is not known.

### `layout-english.lm`

This file also holds how the words were capitalised.
Which texts it was made from, and under which terms, is not known, and no test has pointed to one.

The script makes both files in one run, and it also learns English from the Latin letters in the Thai texts.
If both files were built together from the same Thai texts, this one also learned from the Latin letters in them, and the Thai posts named above are very probably one of its sources too.
As far as CC BY-SA 3.0 applies to this file, the file stays under it.
