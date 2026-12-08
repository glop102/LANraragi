---
description: Run a scan of your Library for potential duplicates.  
---

# 👯 Duplicate Detection

Duplicate Detection is available through the shorcut link at the top of the Index.  

![Dupe Detection page](../.gitbook/assets/duplicates.png)  

This feature looks at archives across your database to try and find duplicates by comparing fingerprints of their cover thumbnails: covers that look alike are found even when they were resized or re-encoded.  
Once dupes have been found, you can automatically keep the better file using a few preset rules looking at archive size/date.  

To use it, first start a scan by clicking "Search for duplicates", and wait for the scan to conclude.  

Each group of potential duplicates is listed in its own table. Tick the archives to delete, or pick a rule to tick every archive except the one it keeps in each group, then click "Mass Delete". You can also delete archives one at a time.  

Deleting archives updates the page without reloading it: the archive leaves its group, and a group with a single archive left goes. Groups are rebuilt when you reload the page.  

{% hint style="info" %}
If you want a more powerful duplicate detector on Windows, consider using the one built into [LRReader](./external-readers.md).
{% endhint %}
