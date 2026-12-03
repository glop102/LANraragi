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

Each group of potential duplicates is listed in its own table. Tick the archives to delete, or pick a rule to tick every archive except the one it keeps in each group, then click "Mass Delete". You can also delete archives one at a time.  

Deleting or marking archives updates the page without reloading it: the archive leaves its group, and a group with a single archive left goes. Groups are rebuilt when you reload the page.  

## How it works

Every page of each archive is shrunk down to a tiny 9x8 grayscale picture, which is turned into a 64-bit fingerprint (a [difference hash](https://www.hackerfactor.com/blog/index.php?/archives/529-Kind-of-Like-That.html)).  
Fingerprints only depend on the overall shapes of a page, so re-encoded, recompressed or resized copies of the same page end up with the same or very close fingerprints.  

Fingerprints are saved in the database, so only new archives need to be read on later scans. The first scan reads every page of your library and can take a while.  

Two archives are duplicates when most pages of _both_ archives are found in the other one: a re-encode, another scan, a copy with an extra credits page...  
Duplicates are grouped together and listed on the page. Archives that only share a few pages, like a single chapter that is also part of a tankoubon, are not duplicates, so two different books that share a chapter are never put in the same group.  

A few things are skipped automatically:  

* Blank or nearly uniform pages, which would otherwise match each other.  
* Pages that show up in more than 10 archives, such as scanlator credit pages or recurring templates.  
* CBW (web) archives, to avoid downloading their pages from remote servers.  

## Ignoring false positives

Use "Not a duplicate" on an archive to never group it with the rest of its group again: its pairs with the others in the group are ignored. Ignored pairs are remembered across scans, and listed at the top of the page so you can undo them. They're forgotten once one of their archives is deleted.  

## Settings

| Setting | Default | Description |
| --- | --- | --- |
| Max difference | 6 | How many of the 64 fingerprint bits can differ for two pages to count as the same image, from 0 to 6. 0 only matches identical-looking pages. Higher values find more copies but also more false positives, and make the comparison step slower. |
| Coverage | 80% | Share of each archive's pages that must be found in the other archive for the two to count as duplicates. |

{% hint style="info" %}
If you want a different duplicate detector on Windows, consider using the one built into [LRReader](./external-readers.md).
{% endhint %}
