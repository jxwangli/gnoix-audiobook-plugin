// 最小示例源：不访问网络，用于验证 Gnoix 听书插件的整条链路。
// 打包：把本目录压缩为 demo.zip，在插件页「从文件导入」即可。
(function () {
  var BOOKS = [
    { title: '示例有声书（一）', bookUrl: 'demo:book:1', coverUrl: '',
      author: '演示作者', intro: '这是一个用于验证插件链路的本地示例，不含任何真实内容。' },
    { title: '示例有声书（二）', bookUrl: 'demo:book:2', coverUrl: '',
      author: '演示作者', intro: '导入后可在发现页搜索“示例”，加入书架并进入播放页。' }
  ];

  registerSource({
    id: 'a1b2c3d4e5f60718293a4b5c6d7e8f90',
    name: '演示源',
    url: 'demo://local',
    description: '本地演示源，验证插件链路',

    categoryMenus: function () {
      return [{ title: '演示', tabs: [{ title: '全部', url: 'demo:all' }] }];
    },

    categoryPage: function (url) {
      return { books: BOOKS, currentPage: 1, totalPage: 1, nextUrl: '' };
    },

    search: function (keywords, page) {
      var hit = BOOKS.filter(function (b) {
        return b.title.indexOf(keywords) >= 0 || b.author.indexOf(keywords) >= 0;
      });
      return { books: hit, totalPage: 1 };
    },

    bookDetail: function (bookUrl, loadEpisodes) {
      var book = BOOKS.filter(function (b) { return b.bookUrl === bookUrl; })[0];
      if (!book) return { episodes: [] };
      var episodes = !loadEpisodes ? [] : [
        { title: '第一集', url: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3' },
        { title: '第二集', url: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-2.mp3' }
      ];
      return {
        episodes: episodes,
        title: book.title,
        author: book.author,
        intro: book.intro,
        coverUrl: book.coverUrl
      };
    },

    // 演示地址本身即音频，无需 audio()；保留该函数以验证兼容层调用链
    audio: function (episodeUrl) {
      return episodeUrl;
    },

    config: [
      { type: 'text', key: 'nickname', label: '昵称（示例）', default: '听众' }
    ],

    onPlaybackState: function (state) {
      host.log('播放状态：' + state);
    }
  });
})();
