---
description: Run a scan of your Library for potential duplicates.  
---

# 👯 Duplicate Detection

Duplicate Detection is available through the shorcut link at the top of the Index.  

![Dupe Detection page](../.gitbook/assets/duplicates.png)  

This feature looks at archives across your database to try and find duplicates by comparing what their pages look like.  
Once dupes have been found, you can automatically keep the better file using a few preset rules looking at archive size/date.  

To use it, adjust the settings if needed, start a scan by clicking "Start searching for duplicates", and wait for the scan to conclude.  
The page shows the scan's progress while it runs, and a summary of the last scan once it's done.  

Results are split into two tabs, each loaded on its own:  

* **Duplicates**: groups of copies of the same archive, one table each. Tick the archives to delete, or pick a rule to tick every archive except the one it keeps in each group, then click "Mass Delete". You can also delete archives one at a time.  
* **Contained**: each proposed parent with the archives found inside it underneath, and how many of their pages are in it. What counts as contained follows the Coverage setting: at 100%, every page of the archive was found in the bigger one. Blank or unreadable pages and pages repeated across many archives, such as common scanlator credits, don't count. Nothing is deleted unless you ask for it.  

Contained archives can be compared with their parent side by side: every page of the contained archive in reading order, next to its match in the parent or next to an empty box when it has none.  

Deleting or marking archives updates the page without reloading it: the archive leaves its group, and a group with a single archive left goes. Groups are rebuilt when you reload the page.  

## How it works

Every page of each archive is shrunk down to a tiny 9x8 grayscale picture, which is turned into a 64-bit fingerprint (a [difference hash](https://www.hackerfactor.com/blog/index.php?/archives/529-Kind-of-Like-That.html)).  
Fingerprints only depend on the overall shapes of a page, so re-encoded, recompressed or resized copies of the same page end up with the same or very close fingerprints.  

Fingerprints are saved in the database, so only new archives need to be read on later scans. The first scan reads every page of your library and can take a while.  

Each pair of archives sharing enough pages is then sorted into one of two kinds:  

* **Duplicate**: most pages of _both_ archives are found in the other one. A re-encode, another scan, a copy with an extra credits page...  
* **Contained**: most pages of the smaller archive are found in the bigger one, but not the other way around. A single chapter that is also part of a tankoubon, for example.  

Pairs that only share some pages, without either covering the other (an anthology and a tankoubon that both include the same chapter, for example), aren't listed. Only duplicates are grouped together, so two different books that share a chapter are never put in the same group.  

A few things are skipped automatically:  

* Blank or nearly uniform pages, which would otherwise match each other.  
* Pages that show up in more than 10 archives, such as scanlator credit pages or recurring templates.  
* CBW (web) archives, to avoid downloading their pages from remote servers.  

## Ignoring false positives

Use "Not a duplicate" on an archive to never group it with the rest of its group again. Use "Not Contained" on a contained archive to stop listing it under that parent: it's still listed under any other parent it was found in, and still grouped with its duplicates.  
Both ignore the pairs involved: an ignored pair is never shown again, as duplicates or as contained. Ignored pairs are remembered across scans, and listed at the top of the page so you can undo them. They're forgotten once one of their archives is deleted.  

## Settings

| Setting | Default | Description |
| --- | --- | --- |
| Max difference | 6 | How many of the 64 fingerprint bits can differ for two pages to count as the same image, from 0 to 6. 0 only matches identical-looking pages. Higher values find more copies but also more false positives, and make the comparison step slower. |
| Coverage | 80% | Share of an archive's pages that must be found in the other archive for it to count as covered. Both covered means duplicates, only the smaller one means contained. |

{% hint style="info" %}
If you want a different duplicate detector on Windows, consider using the one built into [LRReader](./external-readers.md).
{% endhint %}
