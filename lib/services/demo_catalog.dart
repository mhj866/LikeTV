import '../models/iptv_channel.dart';
import '../models/video_item.dart';
import '../models/video_source.dart';

/// 合法开源测试源（Blender 开源电影 & 官方公开 HLS 测试流）
/// 用于首次启动免配置体验聚合搜索、跨源切换、HLS 播放与断点续播。
class DemoCatalog {
  static const demoApiA = 'demo://open-movies-a';
  static const demoApiB = 'demo://open-movies-b';

  static const guangsu = VideoSource(
    id: 'guangsu_vod',
    name: '光速资源',
    apiUrl: 'https://api.guangsuapi.com/api.php/provide/vod',
  );
  static List<VideoSource> defaultSources() => const [
    guangsu,
    VideoSource(
      id: 'ffzy',
      name: '非凡资源',
      apiUrl: 'https://ffzy5.tv/api.php/provide/vod',
    ),
    VideoSource(
      id: 'ffzy_backup',
      name: '非凡资源(备用)',
      apiUrl: 'https://api.ffzyapi.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'haohuazy',
      name: '豪华资源',
      apiUrl: 'https://haohuazy.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'hongniuzy',
      name: '红牛资源',
      apiUrl: 'https://www.hongniuzy2.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'jinyingzy',
      name: '金鹰点播',
      apiUrl: 'https://jinyingzy.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'jyzyapi',
      name: '金鹰资源',
      apiUrl: 'http://jyzyapi.com/provide/vod/from/jinyingm3u8',
    ),
    VideoSource(
      id: 'huyazy',
      name: '虎牙资源',
      apiUrl: 'https://huyazy.net/api.php/provide/vod',
    ),
    VideoSource(
      id: 'subocj',
      name: '速播资源',
      apiUrl: 'https://subocj.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'juliang',
      name: '巨量资源',
      apiUrl: 'https://api.juliang.live/api/provide/vod',
    ),
    VideoSource(
      id: 'ukuapi',
      name: 'U酷影视',
      apiUrl: 'https://api.ukuapi88.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'lovedan',
      name: '艾旦影视',
      apiUrl: 'https://lovedan.net/api.php/provide/vod',
    ),
    VideoSource(
      id: 'mdzyapi',
      name: '魔都资源',
      apiUrl: 'https://www.mdzyapi.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'modu_anime',
      name: '魔都动漫',
      apiUrl: 'https://caiji.moduapi.cc/api.php/provide/vod',
    ),
    VideoSource(
      id: 'iqiyizy',
      name: '爱奇艺资源',
      apiUrl: 'https://iqiyizyapi.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'wujinapi',
      name: '无尽资源',
      apiUrl: 'https://api.wujinapi.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'apibdzy',
      name: '百度资源',
      apiUrl: 'https://api.apibdzy.com/api.php/provide/vod',
    ),
    VideoSource(
      id: '360zy',
      name: '360资源',
      apiUrl: 'https://360zyzz.com/api.php/provide/vod',
    ),
    VideoSource(
      id: 'maoyanapi',
      name: '猫眼资源',
      apiUrl: 'https://api.maoyanapi.top/api.php/provide/vod',
    ),
  ];

  static List<IptvSubscription> defaultIptvSubscriptions() => const [
    IptvSubscription(
      id: 'builtin_hd_57',
      name: 'LikeTV 高清直播源（内置 57 台）',
      url: 'asset://assets/iptv/default_live_57.m3u',
      epg: 'http://epg.51zmt.top:8000/e.xml',
    ),
    IptvSubscription(
      id: 'iptv_org_zho',
      name: 'iptv-org 公开频道 (中文)',
      url: 'https://iptv-org.github.io/iptv/languages/zho.m3u',
    ),
  ];

  static bool isDemoSource(VideoSource source) =>
      source.apiUrl == demoApiA || source.apiUrl == demoApiB;

  static List<VideoItem> itemsFor(VideoSource source) {
    final isB = source.apiUrl == demoApiB;
    final all = <VideoItem>[
      VideoItem(
        vodId: isB ? 'b_bbb' : 'a_bbb',
        sourceId: source.id,
        sourceName: source.name,
        title: '大雄兔 (Big Buck Bunny)',
        posterUrl:
            'https://upload.wikimedia.org/wikipedia/commons/thumb/c/c5/Big_buck_bunny_poster_big.jpg/640px-Big_buck_bunny_poster_big.jpg',
        remarks: isB ? 'HLS 1080P' : '4K / HLS',
        typeName: '开源动画',
        year: '2008',
        area: '荷兰',
        director: 'Sacha Goedegebure',
        actor: 'Blender Foundation',
        description:
            'Blender 基金会出品的经典开源 3D 动画短片（CC-BY 许可），讲述了一只善良的大兔子与森林里三只顽皮啮齿动物之间的趣味故事。',
        playLines: const [
          VideoPlayLine(
            name: 'Mux HLS 线路',
            episodes: [
              VideoEpisode(
                title: '正片 (HLS)',
                url: 'https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8',
              ),
              VideoEpisode(
                title: '正片 (MP4 备用)',
                url:
                    'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4',
              ),
            ],
          ),
        ],
      ),
      VideoItem(
        vodId: isB ? 'b_sintel' : 'a_sintel',
        sourceId: source.id,
        sourceName: source.name,
        title: '辛特尔 (Sintel)',
        posterUrl:
            'https://upload.wikimedia.org/wikipedia/commons/thumb/3/3e/Sintel_poster.jpg/640px-Sintel_poster.jpg',
        remarks: isB ? '高清 MP4' : 'HD 中英',
        typeName: '奇幻动画',
        year: '2010',
        area: '荷兰',
        director: 'Colin Levy',
        actor: 'Halina Reijn, Thom Hoffman',
        description:
            'Blender 基金会开源奇幻短片（CC-BY 许可）。少女 Sintel 为了寻找她曾救助过的小龙 Scales，踏上了一段充满未知与感动的冒险旅程。',
        playLines: const [
          VideoPlayLine(
            name: '官方直链',
            episodes: [
              VideoEpisode(
                title: '正片',
                url:
                    'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/Sintel.mp4',
              ),
            ],
          ),
        ],
      ),
      VideoItem(
        vodId: isB ? 'b_tos' : 'a_tos',
        sourceId: source.id,
        sourceName: source.name,
        title: '钢铁之泪 (Tears of Steel)',
        posterUrl:
            'https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Tears_of_Steel_poster.jpg/640px-Tears_of_Steel_poster.jpg',
        remarks: '科幻 HD',
        typeName: '科幻短片',
        year: '2012',
        area: '荷兰',
        director: 'Ian Hubert',
        actor: 'Derek de Lint, Sergio Hasselbaink',
        description: 'Blender 基金会真人实拍与开源视觉特效结合的科幻短片（CC-BY 许可），故事发生在未来的阿姆斯特丹。',
        playLines: const [
          VideoPlayLine(
            name: '官方直链',
            episodes: [
              VideoEpisode(
                title: '正片',
                url:
                    'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/TearsOfSteel.mp4',
              ),
            ],
          ),
        ],
      ),
      if (!isB)
        VideoItem(
          vodId: 'a_elephants',
          sourceId: source.id,
          sourceName: source.name,
          title: '大象之梦 (Elephants Dream)',
          posterUrl:
              'https://upload.wikimedia.org/wikipedia/commons/thumb/e/e8/Elephants_Dream_s5_both.jpg/640px-Elephants_Dream_s5_both.jpg',
          remarks: '经典开源',
          typeName: '开源动画',
          year: '2006',
          area: '荷兰',
          director: 'Bassam Kurdali',
          actor: 'Tygo Gernandt, Cas Jansen',
          description: '全球首部完全使用开源软件制作的 3D 动画电影，探索了机械世界中的奇异梦境。',
          playLines: const [
            VideoPlayLine(
              name: '官方直链',
              episodes: [
                VideoEpisode(
                  title: '正片',
                  url:
                      'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ElephantsDream.mp4',
                ),
              ],
            ),
          ],
        ),
      if (!isB)
        VideoItem(
          vodId: 'a_apple_hls',
          sourceId: source.id,
          sourceName: source.name,
          title: 'Apple 官方 HLS 多码率测试流',
          posterUrl: '',
          remarks: 'fMP4 HLS',
          typeName: '流媒体测试',
          year: '2024',
          area: '美国',
          director: 'Apple Developer',
          actor: 'HLS fMP4',
          description:
              'Apple 官方公开的自适应码率 HLS (.m3u8) 测试流，适合用来验证播放器缓冲、倍速、进度拖拽与本地代理功能。',
          playLines: const [
            VideoPlayLine(
              name: 'Apple HLS',
              episodes: [
                VideoEpisode(
                  title: '主测试流',
                  url:
                      'https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8',
                ),
              ],
            ),
          ],
        ),
    ];

    return all;
  }

  static List<VideoItem> search(VideoSource source, String keyword) {
    final q = keyword.trim().toLowerCase();
    if (q.isEmpty) return itemsFor(source);
    return itemsFor(source)
        .where(
          (item) =>
              item.title.toLowerCase().contains(q) ||
              item.typeName.toLowerCase().contains(q) ||
              item.description.toLowerCase().contains(q),
        )
        .toList();
  }
}
