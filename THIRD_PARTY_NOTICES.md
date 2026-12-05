# 开源参考说明

本轮曲库布局与 Subsonic 接口流程参考用户提供的本地项目 `C:/Users/lin/Desktop/aonsoku-main`：

- `src/app/pages/home.tsx`
- `src/app/components/home/carousel/header.tsx`、`header-item.tsx`
- `src/app/components/home/preview-list.tsx`
- `src/app/hooks/use-home.tsx`
- `src/service/albums.ts`
- `src/app/components/login/form.tsx`
- `src/store/app.store.ts`、`src/api/httpClient.ts`、`src/api/pingServer.ts`
- “我的”资料库结构参考 `src/app/layout/sidebar.tsx`、`src/routes/routesList.ts`；艺术家、流派、收藏、播放列表和电台流程参考 `src/service/artists.ts`、`genres.ts`、`star.ts`、`playlists.ts`、`radios.ts` 及对应的响应类型。

ArkUI 页面及平台服务为本工程原生适配实现，没有直接引入 React/Tailwind 或上游运行时依赖。
上游采用 MIT 许可（Copyright (c) 2026 Victor Alves），许可原文保留在 `third_party/aonsoku/LICENSE.txt`。
用户提供的参考目录未被修改。

## 歌词公开接口

歌词适配为本项目原创实现，没有复制或打包下列服务的源码，也不随应用分发歌词数据。

- OpenSubsonic `getLyricsBySongId` / 结构化歌词： https://opensubsonic.netlify.app/docs/endpoints/getlyricsbysongid/ 、 https://opensubsonic.netlify.app/docs/responses/structuredlyrics/
- Subsonic `getLyrics`、`getStarred2`、`star/unstar`： https://www.subsonic.org/pages/api.jsp
- LRCLIB： https://lrclib.net/docs ，项目与 API 说明 https://github.com/tranxuanthang/lrclib 。无需 API Key；客户端请求使用可识别的应用名/版本标识。公开发布时应按该服务要求补充项目主页或有效联系信息。
- lyrics.ovh： https://lyricsovh.docs.apiary.io/ ，服务说明与源码 https://github.com/Lyrics-ovh/lyrics.ovh 。作为无同步时间轴的纯文本后备，不保证覆盖率或可用性。

公共歌词来源默认关闭，设置中告知启用后会发送的歌曲元数据；所有请求使用固定 HTTPS 站点，不携带 Navidrome 身份或鉴权信息。歌词著作权归原作者或相关权利人，服务可访问并不意味着歌词本身为开放许可；本项目不宣称拥有或重新授权歌词。
