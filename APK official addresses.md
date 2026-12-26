# Official addresses found in MediaBox.apk

Tested from this Mac on 26 December 2026. "Works" means a video or audio segment (or the feed) actually downloaded.
Pirate, torrent, Telegram-group and paid-channel sources are left out.

## Live TV

| Channel | Address in the APK | Result | Used in IthaMedia |
|---|---|---|---|
| Reshet 13 | https://reshet.g-mana.live/media/6f10d1da-0803-48d9-9272-57a811958974/mainManifest.m3u8 | Works | Same address |
| Kan 11 | https://kan11.media.kan.org.il/hls/live/2024514/2024514/master.m3u8 | Dead (host retired) | https://kancdn.medonecdn.net/livehls/oil/kancdn-live/live/kan11/live.livx/playlist.m3u8 |
| Kan Educational (23) | https://kan23.media.kan.org.il/hls/live/2024691/2024691/master.m3u8 | Dead (host retired) | https://kancdn.medonecdn.net/livehls/oil/kancdn-live/live/kan_edu/live.livx/playlist.m3u8 |
| Makan 33 | https://makan.media.kan.org.il/hls/live/2024680/2024680/master.m3u8 | Dead (host retired) | https://kancdn.medonecdn.net/livehls/oil/kancdn-live/live/makan/live.livx/playlist.m3u8 |
| Keshet 12 | https://mako-streaming.akamaized.net/direct/hls/live/2033791/k12/index.m3u8 | Refused (403) without a ticket | Through mako's free ticket: https://www.mako.co.il/mako-vod-live-tv/VOD-6540b8dcb64fd31006.htm |
| Keshet 12 (N12) | https://mako-streaming.akamaized.net/n12/hls/live/2103938/k12/index.m3u8 | Refused (403) | None |
| Keshet 12 (N12, second) | https://mako-streaming.akamaized.net/n12/hls/live/2041434/n12_b/index.m3u8 | Not tested | None |
| Keshet 12 (rewind) | https://mako-streaming.akamaized.net/stream/hls/live/2033791/k12dvr/index.m3u8 | Not tested | None |
| Channel 24 | https://mako-streaming.akamaized.net/direct/hls/live/2035340/ch24live/index.m3u8 | Refused (403) | None |
| Now 14 | https://ch14channel14content-ioriver-cdn.encoders.immergo.tv/master.m3u8 | Down (502) | https://r.il.cdn-redge.media/livehls/oil/ch14/live/ch14/live.livx/playlist.m3u8 |
| Knesset | https://contact.gostreaming.tv/Knesset/myStream/playlist.m3u8 | Dead (404) | None |
| Knesset (second) | https://w1.013.gostreaming.tv/Knesset/myStream/playlist.m3u8 | No answer | None |
| Walla News | https://cdn-uw2-prod.tsv2.amagi.tv/linear/amg01742-walla-wallanews-ono/playlist.m3u8 | Dead | None |
| Economy Channel | https://r.il.cdn-redge.media/livehls/oil/calcala/live/channel10/live.livx/playlist.m3u8 | Empty stream | https://r.il.cdn-redge.media/livehls/oil/calcala-live/live/channel10/live.livx/playlist.m3u8 |
| Kabbalah for the People (66) | https://edge2.il.kab.tv/live/tv66-heb-high/chunks.m3u8 | Works | Same address |
| Hidabroot (97) | https://cdn.cybercdn.live/HidabrootIL/Live97/playlist.m3u8 | Works | Same address |

Channel 12's servers only accept a short-lived ticket. The APK asks for a free, anonymous one at
http://mass.mako.co.il/ClicksStatistics/entitlementsServicesV2.jsp, and IthaMedia does the same. The other Keshet addresses above were not retested with a ticket.

## Radio and music

| Station | Address in the APK | Result | Used in IthaMedia |
|---|---|---|---|
| 99FM / eco99 | https://99.mediacast.co.il/99fm_aac?.m4a | Works | https://eco-live.mediacast.co.il/99fm_aac |
| eco99 music sets (RSS) | https://eco99fm.maariv.co.il/RSS_MusicChannels_Index/ | Works | Not used |
| Radius 100FM (station list page) | https://digital.100fm.co.il/app/ | Works | Its stations are built in |
| 1.FM (station list) | https://www.1.fm/stplaylist | Dead (404) | None |
| 1.FM (genres) | https://www.1.fm/genrelist | Not tested | None |

## Podcasts

| Podcast | Address in the APK | Result | Used in IthaMedia |
|---|---|---|---|
| One a Day (אחד ביום), N12 | https://www.omnycontent.com/d/playlist/2ee97a4e-8795-4260-9648-accf00a38c6a/ac2da21e-2193-4683-bcb5-accf011076ad/409bad89-c4c2-46cb-b69b-accf01152781/podcast.rss | Works | Yes |
| Hayot Kiss (חיות כיס), Kan | https://www.omnycontent.com/d/playlist/23f697a0-7e6a-4e96-a223-a82c00962b12/dbe32976-5401-4c93-87ed-a919008d58ae/1ea69f94-8d46-4ff2-aaca-a919008d58b8/podcast.rss | Works | Yes |
| The Submarine (הצוללת), Globes | https://www.omnycontent.com/d/playlist/2b205f04-5ead-4e7a-9f30-a8d9007aa8c1/7c1eb7f0-9f1c-4b18-a5ef-aa2300f6f390/83ad6e02-49a1-45d1-adff-aa2300f9a658/podcast.rss | Works | Yes |
| Unidentified | https://www.omnycontent.com/d/playlist/178d72a7-a889-4132-8008-a5cc014ed109/13b01155-0ca3-4986-948b-aca700cc2e98/98131c2e-a724-44e8-85f2-aca700ccc0ce/podcast.rss | Dead (404) | None |

## Broadcaster websites the APK reads for on-demand shows

| Broadcaster | Addresses |
|---|---|
| Kan | https://www.kan.org.il/lobby/kan11/ , https://www.kan.org.il/lobby/kan-box/ , https://www.kan.org.il/lobby/series/ , https://www.kan.org.il/lobby/newstv/ , https://www.kan.org.il/lobby/digital-lobby/ , https://archive.kan.org.il/main/vod/ , https://www.kankids.org.il |
| Mako (12) | https://www.mako.co.il/ |
| Reshet 13 | https://13tv.co.il/vod/ , https://13tv.co.il/allshows/screen/1170108/ , https://13tv.co.il/news/13-programs/ , https://13tv.co.il/general/programs/ |
