# Reading an APK's code with dex.py

`dex.py` needs only Python 3. It reads files and never runs any of the app's code.

## 1. Unpack the code

An APK is a ZIP file. The app's compiled code is in `classes.dex`, `classes2.dex` and so on.

```bash
mkdir -p apk && unzip -o MediaBox.apk 'classes*.dex' -d apk
```

## 2. Find which methods use some text

Mode `l` lists methods that contain a matching string. Start from something you know, such as a site name or an address.

```bash
python3 dex.py l 'entitlementsServices' apk/classes*.dex
```

Each result looks like this:

```
## classes.dex Lcom/example/idan/box/Tasks/LiveTv/MAKO_Channels;-><init>
```

That is the file, the class (`MAKO_Channels`) and the method after `->`. `<init>` is the constructor.

## 3. Read a method

Mode `m` searches by method name and prints the steps. Mode `s` prints the steps of every method that uses a string.

```bash
python3 dex.py m 'LiveTv/MAKO_Channels;->Step3' apk/classes.dex
```

| Line | Meaning |
|---|---|
| `22 v3 = "?et=gt&lp="` | At position 22, that text goes into register `v3`. Registers are the method's temporary slots. |
| `call X;->append [2, 3]` | Calls `append` on class `X` with registers `v2` and `v3`. For most calls the first is the object itself. |
| `v8 = result` | Stores what the last call returned. |
| `iget` / `iput` | Reads / writes a field of an object. |
| `sget` / `sput` | Reads / writes a field of a class. |
| `branch` | An `if` or a jump. Where it goes is not shown. |

## 4. Worked example: channel 12

1. **Find the classes.** Searching for `entitlementsServices` leads to `MAKO_Channels` (live) and `Channel12GetVodTicketAsyncTask` (on-demand).
2. **Look at the constructor.** It holds two addresses: `AjaxPage?...playlist.jsp` and `entitlementsServicesV2.jsp`.
3. **Read `Step1`, `Step2`, `Step3` in order.** Look at the strings and the network calls (`execute`):
   - `Step1` reads `channelId` and `galleryChannelId` from the programme's page.
   - `Step2` reads the `media` list, which gives a video address and a server name.
   - `Step3` builds `?et=gt&lp=` + path + `&rv=` + server, then reads `tickets`, `ticket`.
4. **Put it together.** Programme page, playlist, ticket, then video address + `?` or `&` + ticket.
5. **Confirm it.** Reading code only gives a theory. The same requests were then made directly, and the streams played.

IthaMedia does this in `IthaMedia/IthaMedia/Core/VOD.swift`, in `Keshet.stream`.

## Limits

- It skips instructions it doesn't know how to print, such as arithmetic and array access, so a listing is an outline rather than full source code.
- Text that the app scrambles shows up scrambled, for example in `Utils;->getChannel12CdnParam`.
- For readable Java-like source, use [JADX](https://github.com/skylot/jadx), a free decompiler.
