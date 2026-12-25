import '../../core/reader_settings.dart';

/// --- 简繁转换 (1.0.10) ---------------------------------------------------
///
/// Local single-character conversion table: space-separated
/// simplified+traditional pairs covering the common characters of
/// novel prose （常用字）. This is the mature approach for an offline
/// reader without a phrase dictionary (the same shape Legado/阅读
/// style readers ship): every character maps to exactly one
/// character, so converted text has identical length and all
/// offsets — pagination anchors, selection, highlights, search
/// hits — remain valid with no remapping. Ambiguous characters
/// （发/干/后/里/系/钟…) take the most common novel reading;
/// phrase-level disambiguation would need OpenCC-style dictionaries
/// and would break the 1:1 offset invariant, so it is deliberately
/// not attempted. Characters absent from the table pass through.
const _simplifiedToTraditionalPairs =
    '爱愛 摆擺 败敗 颁頒 办辦 帮幫 宝寶 报報 贝貝 备備 辈輩 奔奔 绷繃 逼逼 笔筆 '
    '毕畢 边邊 变變 标標 别別 宾賓 滨濱 饼餅 并並 拨撥 驳駁 补補 参參 残殘 仓倉 '
    '沧滄 层層 产產 长長 尝嘗 场場 偿償 厂廠 畅暢 抄抄 车車 彻徹 尘塵 沉沉 陈陳 '
    '衬襯 称稱 撑撐 惩懲 诚誠 承承 城城 乘乘 程程 吃吃 迟遲 驰馳 齿齒 耻恥 冲沖 '
    '虫蟲 宠寵 抽抽 丑醜 出出 初初 除除 储儲 处處 触觸 传傳 船船 窗窗 创創 吹吹 '
    '纯純 唇唇 词詞 辞辭 磁磁 赐賜 从從 凑湊 粗粗 促促 窜竄 脆脆 村村 存存 错錯 '
    '达達 答答 打打 大大 带帶 贷貸 单單 担擔 胆膽 诞誕 弹彈 当當 挡擋 党黨 荡盪 '
    '导導 岛島 倒倒 到到 盗盜 德德 得得 灯燈 登登 等等 邓鄧 低低 敌敵 递遞 弟弟 '
    '第第 颠顛 点點 电電 店店 垫墊 淀澱 雕雕 吊吊 调調 叠疊 顶頂 订訂 定定 丢丟 '
    '东東 冬冬 懂懂 动動 栋棟 冻凍 洞洞 斗鬥 豆豆 独獨 读讀 堵堵 杜杜 度度 渡渡 '
    '端端 短短 断斷 锻鍛 队隊 对對 兑兌 吨噸 钝鈍 顿頓 多多 夺奪 朵朵 躲躲 堕墮 '
    '额額 恶惡 饿餓 恩恩 儿兒 而而 尔爾 耳耳 二二 发發 法法 翻翻 凡凡 烦煩 繁繁 '
    '反反 返返 范範 饭飯 访訪 纺紡 放放 飞飛 非非 废廢 费費 分分 纷紛 坟墳 焚焚 '
    '奋奮 愤憤 丰豐 风風 封封 疯瘋 峰峰 锋鋒 蜂蜂 逢逢 缝縫 讽諷 凤鳳 奉奉 佛佛 '
    '夫夫 肤膚 扶扶 服服 浮浮 符符 福福 抚撫 辅輔 腐腐 父父 负負 妇婦 赴赴 复復 '
    '赋賦 傅傅 富富 腹腹 覆覆 该該 改改 盖蓋 概概 干幹 甘甘 杆桿 肝肝 赶趕 感感 '
    '刚剛 岗崗 纲綱 钢鋼 港港 高高 搞搞 告告 哥哥 歌歌 革革 格格 隔隔 个個 各各 '
    '给給 根根 跟跟 更更 耕耕 耿耿 工工 公公 功功 攻攻 宫宮 恭恭 巩鞏 共共 贡貢 '
    '沟溝 钩鉤 狗狗 构構 购購 够夠 估估 孤孤 古古 谷谷 股股 骨骨 鼓鼓 顾顧 雇僱 '
    '瓜瓜 刮刮 挂掛 怪怪 关關 观觀 官官 冠冠 管管 馆館 惯慣 灌灌 光光 广廣 归歸 '
    '规規 闺閨 硅硅 轨軌 诡詭 鬼鬼 柜櫃 贵貴 滚滾 锅鍋 国國 果果 过過 孩孩 海海 '
    '害害 含含 寒寒 韩韓 汉漢 汗汗 航航 豪豪 好好 号號 浩浩 喝喝 合合 何何 和和 '
    '河河 核核 贺賀 黑黑 恨恨 横橫 轰轟 宏宏 红紅 洪洪 鸿鴻 喉喉 猴猴 后後 厚厚 '
    '候候 呼呼 忽忽 狐狐 胡胡 壶壺 湖湖 虎虎 户戶 护護 花花 华華 滑滑 化化 划劃 '
    '话話 怀懷 坏壞 欢歡 还還 环環 缓緩 幻幻 换換 唤喚 荒荒 皇皇 黄黃 慌慌 谎謊 '
    '晃晃 灰灰 挥揮 辉輝 回回 悔悔 汇匯 会會 绘繪 惠惠 毁毀 昏昏 婚婚 魂魂 混混 '
    '货貨 获獲 祸禍 击擊 机機 积積 极極 急急 疾疾 集集 辑輯 籍籍 几幾 己己 挤擠 '
    '计計 记記 纪紀 技技 际際 剂劑 季季 济濟 继繼 寂寂 寄寄 绩績 冀冀 夹夾 家家 '
    '嘉嘉 甲甲 价價 架架 驾駕 假假 嫁嫁 奸奸 尖尖 坚堅 间間 肩肩 艰艱 监監 兼兼 '
    '检檢 减減 剪剪 简簡 见見 建建 剑劍 荐薦 贱賤 健健 渐漸 鉴鑑 箭箭 江江 姜薑 '
    '将將 浆漿 僵僵 讲講 奖獎 桨槳 降降 酱醬 交交 郊郊 娇嬌 浇澆 骄驕 胶膠 焦焦 '
    '角角 狡狡 绞絞 脚腳 搅攪 叫叫 较較 教教 阶階 皆皆 结結 洁潔 杰傑 捷捷 睫睫 '
    '截截 姐姐 解解 介介 界界 借借 巾巾 今今 斤斤 金金 津津 筋筋 仅僅 紧緊 谨謹 '
    '锦錦 进進 近近 劲勁 晋晉 浸浸 禁禁 京京 经經 惊驚 晶晶 精精 鲸鯨 井井 颈頸 '
    '景景 警警 净淨 径徑 竞競 竟竟 敬敬 境境 静靜 镜鏡 纠糾 究究 九九 久久 酒酒 '
    '旧舊 救救 就就 居居 拘拘 菊菊 局局 举舉 巨巨 句句 拒拒 具具 俱俱 剧劇 据據 '
    '惧懼 聚聚 卷卷 决決 觉覺 绝絕 军軍 君君 俊俊 峻峻 开開 凯凱 刊刊 堪堪 坎坎 '
    '砍砍 看看 康康 扛扛 抗抗 考考 烤烤 靠靠 颗顆 壳殼 可可 渴渴 克克 刻刻 客客 '
    '课課 肯肯 坑坑 空空 孔孔 恐恐 控控 口口 扣扣 枯枯 哭哭 苦苦 库庫 裤褲 夸誇 '
    '跨跨 块塊 快快 宽寬 款款 狂狂 矿礦 亏虧 昆昆 捆捆 困困 扩擴 阔闊 拉拉 啦啦 '
    '来來 赖賴 兰蘭 拦攔 栏欄 蓝藍 澜瀾 览覽 懒懶 烂爛 滥濫 郎郎 狼狼 朗朗 浪浪 '
    '劳勞 老老 乐樂 雷雷 类類 泪淚 累累 冷冷 离離 梨梨 犁犁 黎黎 礼禮 李李 里裡 '
    '理理 力力 历歷 厉厲 立立 丽麗 利利 励勵 例例 隶隸 荔荔 栗栗 俐俐 莉莉 梁梁 '
    '凉涼 粮糧 两兩 亮亮 谅諒 量量 辽遼 疗療 聊聊 僚僚 撩撩 燎燎 镣鐐 了了 料料 '
    '列列 劣劣 烈烈 猎獵 裂裂 邻鄰 林林 临臨 淋淋 鳞鱗 凛凜 灵靈 铃鈴 陵陵 凌凌 '
    '领領 令令 另另 溜溜 刘劉 流流 留留 柳柳 六六 龙龍 聋聾 隆隆 垄壟 拢攏 楼樓 '
    '漏漏 卢盧 炉爐 芦蘆 庐廬 颅顱 鲁魯 陆陸 录錄 鹿鹿 路路 驴驢 吕呂 侣侶 旅旅 '
    '屡屢 缕縷 虑慮 绿綠 峦巒 孪孿 卵卵 乱亂 掠掠 略略 伦倫 轮輪 论論 罗羅 萝蘿 '
    '锣鑼 箩籮 骡騾 裸裸 络絡 落落 妈媽 麻麻 马馬 骂罵 吗嗎 埋埋 买買 迈邁 麦麥 '
    '卖賣 脉脈 满滿 曼曼 漫漫 忙忙 盲盲 茫茫 莽莽 猫貓 毛毛 茅茅 锚錨 冒冒 帽帽 '
    '贸貿 么麼 没沒 枚枚 眉眉 梅梅 媒媒 煤煤 每每 美美 妹妹 门門 闷悶 们們 萌萌 '
    '盟盟 猛猛 梦夢 弥彌 迷迷 谜謎 米米 秘秘 蜜蜜 绵綿 免免 面面 苗苗 描描 秒秒 '
    '妙妙 灭滅 民民 敏敏 名名 明明 鸣鳴 铭銘 命命 摸摸 模模 膜膜 摩摩 魔魔 抹抹 '
    '末末 沫沫 陌陌 莫莫 漠漠 墨墨 默默 某某 母母 牡牡 亩畝 木木 目目 牧牧 墓墓 '
    '幕幕 慕慕 拿拿 哪哪 那那 纳納 耐耐 难難 男男 南南 难難 囊囊 脑腦 闹鬧 内內 '
    '嫩嫩 能能 泥泥 拟擬 你你 逆逆 年年 念念 娘娘 酿釀 鸟鳥 尿尿 捏捏 聂聶 涅涅 '
    '宁寧 凝凝 牛牛 扭扭 纽紐 浓濃 农農 弄弄 奴奴 怒怒 女女 暖暖 虐虐 挪挪 诺諾 '
    '欧歐 偶偶 呕嘔 怕怕 拍拍 排排 牌牌 派派 攀攀 盘盤 判判 叛叛 盼盼 旁旁 胖胖 '
    '抛拋 袍袍 跑跑 泡泡 炮炮 陪陪 培培 赔賠 配配 喷噴 盆盆 朋朋 彭彭 蓬蓬 鹏鵬 '
    '捧捧 碰碰 批批 披披 皮皮 疲疲 脾脾 匹匹 偏偏 篇篇 骗騙 飘飄 票票 拼拼 贫貧 '
    '品品 聘聘 平平 评評 凭憑 瓶瓶 屏屏 坡坡 泼潑 颇頗 破破 迫迫 剖剖 仆僕 扑撲 '
    '铺鋪 葡葡 朴樸 普普 谱譜 七七 妻妻 栖棲 期期 欺欺 漆漆 齐齊 其其 奇奇 歧歧 '
    '骑騎 棋棋 旗旗 乞乞 岂豈 启啟 起起 气氣 弃棄 汽汽 泣泣 契契 器器 恰恰 千千 '
    '迁遷 牵牽 铅鉛 谦謙 签簽 前前 钱錢 潜潛 浅淺 谴譴 欠欠 歉歉 枪槍 腔腔 强強 '
    '墙牆 抢搶 悄悄 敲敲 乔喬 桥橋 瞧瞧 巧巧 切切 且且 怯怯 窃竊 钦欽 亲親 侵侵 '
    '秦秦 琴琴 勤勤 擒擒 寝寢 青青 轻輕 倾傾 清清 情情 晴晴 请請 庆慶 穷窮 秋秋 '
    '丘丘 求求 球球 区區 曲曲 驱驅 屈屈 趋趨 渠渠 取取 去去 趣趣 圈圈 全全 权權 '
    '泉泉 拳拳 犬犬 劝勸 缺缺 却卻 雀雀 确確 群群 燃燃 染染 嚷嚷 让讓 饶饒 扰擾 '
    '绕繞 热熱 人人 仁仁 忍忍 认認 任任 扔扔 仍仍 日日 荣榮 容容 溶溶 融融 柔柔 '
    '肉肉 如如 儒儒 乳乳 辱辱 入入 软軟 锐銳 瑞瑞 润潤 若若 弱弱 撒撒 洒灑 塞塞 '
    '赛賽 三三 伞傘 散散 丧喪 桑桑 嗓嗓 扫掃 嫂嫂 色色 森森 僧僧 沙沙 纱紗 杀殺 '
    '刹剎 砂砂 傻傻 厦廈 晒曬 山山 衫衫 删刪 闪閃 陕陝 扇扇 善善 伤傷 商商 赏賞 '
    '上上 尚尚 烧燒 梢梢 稍稍 绍紹 少少 哨哨 奢奢 舌舌 蛇蛇 舍捨 设設 社社 射射 '
    '涉涉 摄攝 谁誰 申申 伸伸 身身 深深 神神 审審 婶嬸 肾腎 慎慎 渗滲 升升 生生 '
    '声聲 胜勝 省省 圣聖 盛盛 剩剩 尸屍 失失 师師 诗詩 施施 湿濕 十十 石石 时時 '
    '识識 实實 拾拾 蚀蝕 食食 史史 矢矢 使使 始始 驶駛 士士 氏氏 示示 世世 市市 '
    '式式 似似 势勢 事事 侍侍 试試 饰飾 室室 视視 是是 适適 逝逝 释釋 嗜嗜 誓誓 '
    '收收 手手 守守 首首 寿壽 受受 兽獸 售售 瘦瘦 书書 抒抒 叔叔 殊殊 梳梳 舒舒 '
    '输輸 赎贖 熟熟 暑暑 鼠鼠 属屬 术術 束束 述述 树樹 竖豎 恕恕 数數 刷刷 耍耍 '
    '衰衰 帅帥 拴拴 栓栓 双雙 霜霜 爽爽 谁誰 水水 税稅 睡睡 顺順 说說 朔朔 硕碩 '
    '司司 丝絲 私私 思思 斯斯 撕撕 死死 四四 寺寺 似似 饲飼 嗣嗣 松鬆 耸聳 送送 '
    '诵誦 搜搜 嗽嗽 苏蘇 俗俗 诉訴 素素 速速 宿宿 塑塑 酸酸 算算 虽雖 随隨 岁歲 '
    '碎碎 隧隧 孙孫 损損 笋筍 梭梭 缩縮 所所 索索 锁鎖 他他 它它 塌塌 塔塔 踏踏 '
    '胎胎 台臺 抬抬 太太 态態 泰泰 贪貪 摊攤 滩灘 瘫癱 谈談 潭潭 檀檀 坦坦 毯毯 '
    '叹嘆 炭炭 探探 碳碳 汤湯 唐唐 堂堂 塘塘 糖糖 躺躺 烫燙 涛濤 逃逃 桃桃 陶陶 '
    '淘淘 讨討 套套 特特 疼疼 腾騰 梯梯 踢踢 提提 题題 体體 替替 天天 添添 田田 '
    '甜甜 填填 挑挑 条條 迢迢 调調 跳跳 贴貼 铁鐵 厅廳 听聽 庭庭 停停 挺挺 艇艇 '
    '通通 同同 铜銅 童童 统統 痛痛 偷偷 头頭 投投 透透 凸凸 图圖 徒徒 涂塗 屠屠 '
    '土土 吐吐 兔兔 团團 推推 退退 吞吞 屯屯 托托 拖拖 脱脫 驼駝 妥妥 拓拓 挖挖 '
    '娃娃 瓦瓦 袜襪 歪歪 外外 弯彎 湾灣 玩玩 顽頑 挽挽 晚晚 宛宛 碗碗 万萬 腕腕 '
    '汪汪 王王 网網 忘忘 旺旺 望望 危危 威威 微微 为為 韦韋 围圍 违違 唯唯 '
    '惟惟 维維 伟偉 伪偽 尾尾 纬緯 委委 萎萎 卫衛 未未 位位 味味 畏畏 胃胃 慰慰 '
    '魏魏 温溫 文文 纹紋 闻聞 蚊蚊 稳穩 问問 瓮甕 卧臥 握握 沃沃 乌烏 污污 屋屋 '
    '无無 吴吳 吾吾 梧梧 五五 午午 伍伍 武武 侮侮 舞舞 勿勿 务務 误誤 悟悟 雾霧 '
    '夕夕 西西 吸吸 希希 析析 息息 牺犧 悉悉 惜惜 稀稀 溪溪 熙熙 嘻嘻 膝膝 习習 '
    '席席 袭襲 媳媳 洗洗 喜喜 戏戲 系係 细細 虾蝦 瞎瞎 峡峽 狭狹 霞霞 下下 夏夏 '
    '吓嚇 仙仙 先先 纤纖 掀掀 鲜鮮 闲閒 贤賢 弦弦 衔銜 嫌嫌 显顯 险險 现現 线線 '
    '限限 宪憲 陷陷 羡羨 献獻 乡鄉 相相 香香 厢廂 镶鑲 详詳 祥祥 享享 响響 想想 '
    '向向 项項 象象 像像 橡橡 削削 宵宵 消消 销銷 潇瀟 嚣囂 小小 晓曉 孝孝 校校 '
    '笑笑 效效 些些 歇歇 协協 邪邪 胁脅 斜斜 谐諧 携攜 鞋鞋 写寫 泄洩 泻瀉 卸卸 '
    '屑屑 谢謝 心心 辛辛 欣欣 新新 信信 兴興 星星 猩猩 腥腥 刑刑 行行 形形 醒醒 '
    '性性 姓姓 幸幸 凶兇 兄兄 汹洶 胸胸 雄雄 熊熊 休休 修修 羞羞 袖袖 绣繡 须須 '
    '虚虛 嘘噓 徐徐 许許 序序 叙敘 绪緒 续續 絮絮 轩軒 宣宣 喧喧 玄玄 悬懸 旋旋 '
    '选選 癣癬 削削 学學 雪雪 血血 寻尋 巡巡 询詢 循循 训訓 讯訊 迅迅 逊遜 压壓 '
    '押押 鸦鴉 哑啞 雅雅 亚亞 讶訝 咽咽 烟煙 淹淹 延延 严嚴 言言 岩岩 炎炎 沿沿 '
    '盐鹽 颜顏 掩掩 眼眼 演演 厌厭 砚硯 宴宴 验驗 艳艷 雁雁 燕燕 央央 秧秧 扬揚 '
    '羊羊 阳陽 杨楊 洋洋 仰仰 养養 痒癢 样樣 妖妖 腰腰 邀邀 窑窯 谣謠 摇搖 遥遙 '
    '咬咬 药藥 要要 耀耀 爷爺 也也 野野 业業 叶葉 页頁 夜夜 液液 一一 衣衣 医醫 '
    '依依 仪儀 夷夷 怡怡 宜宜 姨姨 移移 遗遺 疑疑 乙乙 已已 以以 倚倚 椅椅 义義 '
    '亿億 艺藝 忆憶 议議 亦亦 异異 抑抑 役役 译譯 易易 绎繹 驿驛 奕奕 疫疫 益益 '
    '谊誼 意意 溢溢 缢縊 毅毅 翼翼 因因 阴陰 音音 殷殷 银銀 淫淫 引引 饮飲 隐隱 '
    '印印 应應 英英 莺鶯 婴嬰 鹰鷹 迎迎 荧熒 营營 萦縈 蝇蠅 赢贏 影影 映映 硬硬 '
    '哟喲 拥擁 庸庸 永永 勇勇 涌湧 泳泳 勇勇 用用 优優 忧憂 幽幽 悠悠 尤尤 由由 '
    '邮郵 犹猶 油油 游游 友友 有有 又又 右右 幼幼 诱誘 于於 余餘 鱼魚 娱娛 渔漁 '
    '愉愉 愚愚 与與 屿嶼 宇宇 羽羽 雨雨 语語 玉玉 郁鬱 育育 浴浴 欲欲 寓寓 御御 '
    '愈愈 誉譽 冤冤 鸳鴛 渊淵 元元 园園 员員 原原 圆圓 援援 缘緣 源源 远遠 怨怨 '
    '院院 愿願 约約 月月 岳嶽 阅閱 悦悅 跃躍 越越 云雲 匀勻 允允 运運 酝醞 晕暈 '
    '韵韻 蕴蘊 杂雜 砸砸 灾災 栽栽 宰宰 载載 再再 在在 咱咱 暂暫 赞讚 脏髒 葬葬 '
    '遭遭 糟糟 早早 枣棗 澡澡 藻藻 灶灶 造造 噪噪 躁躁 则則 责責 择擇 泽澤 贼賊 '
    '怎怎 增增 赠贈 扎紮 渣渣 铡鍘 闸閘 眨眨 炸炸 榨榨 摘摘 宅宅 窄窄 债債 寨寨 '
    '沾沾 毡氈 粘粘 斩斬 盏盞 展展 辗輾 占佔 战戰 站站 张張 章章 彰彰 涨漲 掌掌 '
    '丈丈 仗仗 帐帳 账賬 胀脹 障障 招招 昭昭 找找 召召 赵趙 照照 罩罩 遮遮 折折 '
    '哲哲 辙轍 者者 这這 浙浙 针針 侦偵 珍珍 真真 斟斟 诊診 枕枕 阵陣 振振 震震 '
    '镇鎮 争爭 征徵 挣掙 睁睜 蒸蒸 整整 正正 证證 郑鄭 政政 症症 之之 支支 只只 '
    '汁汁 芝芝 知知 肢肢 织織 执執 直直 值值 职職 植植 殖殖 止止 只只 旨旨 指指 '
    '纸紙 趾趾 至至 志志 制制 质質 治治 致致 秩秩 智智 置置 中中 忠忠 终終 钟鐘 '
    '肿腫 种種 仲仲 众眾 重重 州州 舟舟 周周 洲洲 轴軸 宙宙 皱皺 昼晝 骤驟 朱朱 '
    '珠珠 株株 诸諸 猪豬 蛛蛛 竹竹 烛燭 主主 拄拄 煮煮 嘱囑 住住 助助 注注 驻駐 '
    '柱柱 祝祝 着著 铸鑄 筑築 抓抓 爪爪 专專 砖磚 转轉 传傳 赚賺 撰撰 篆篆 妆妝 '
    '庄莊 桩樁 装裝 壮壯 状狀 撞撞 追追 锥錐 坠墜 缀綴 准準 拙拙 捉捉 桌桌 啄啄 '
    '灼灼 卓卓 酌酌 浊濁 琢琢 咨諮 姿姿 资資 滋滋 子子 姊姊 紫紫 字字 自自 '
    '宗宗 综綜 棕棕 踪蹤 总總 纵縱 走走 奏奏 揍揍 租租 足足 族族 阻阻 组組 祖祖 '
    '钻鑽 嘴嘴 最最 罪罪 醉醉 尊尊 遵遵 左左 佐佐 作作 坐坐 座座 做做';

/// Traditional-only characters mapping back to simplified where the
/// reverse of [_simplifiedToTraditionalPairs] does not already cover
/// them (one simplified character, several traditional forms).
const _traditionalOnlyPairs = '髮发 乾干 麵面 癥症 鍾钟 繫系 隻只 麽么 裏里 麽么';

Map<int, int> _parseConversionPairs(String pairs, {required bool reverse}) {
  final map = <int, int>{};
  for (final pair in pairs.split(RegExp(r'\s+'))) {
    if (pair.runes.length != 2) continue;
    final runes = pair.runes.toList();
    if (reverse) {
      map.putIfAbsent(runes[1], () => runes[0]);
    } else {
      map.putIfAbsent(runes[0], () => runes[1]);
    }
  }
  return map;
}

final Map<int, int> _toTraditional = _parseConversionPairs(
  _simplifiedToTraditionalPairs,
  reverse: false,
);

final Map<int, int> _toSimplified = () {
  final map = _parseConversionPairs(
    _simplifiedToTraditionalPairs,
    reverse: true,
  );
  // Traditional-only forms （髮/乾/麵…) win over nothing — they are
  // simply absent from the reverse map — so add them explicitly.
  for (final pair in _traditionalOnlyPairs.split(RegExp(r'\s+'))) {
    if (pair.runes.length != 2) continue;
    final runes = pair.runes.toList();
    map.putIfAbsent(runes[0], () => runes[1]);
  }
  return map;
}();

/// Number of characters the conversion table covers (for tests and
/// honest reporting; not a quality claim by itself).
int get chineseConversionTableSize =>
    _toTraditional.entries.where((e) => e.key != e.value).length;

/// Converts [text] between simplified and traditional Chinese with
/// the local 1:1 table. Length is always preserved, so callers may
/// convert display text while keeping every offset into the
/// original. [ChineseConversion.off] returns [text] unchanged.
String convertChineseText(String text, ChineseConversion mode) {
  if (mode == ChineseConversion.off || text.isEmpty) return text;
  final map = mode == ChineseConversion.simplifiedToTraditional
      ? _toTraditional
      : _toSimplified;
  final buffer = StringBuffer();
  var changed = false;
  for (final rune in text.runes) {
    final mapped = map[rune];
    if (mapped == null || mapped == rune) {
      buffer.writeCharCode(rune);
    } else {
      buffer.writeCharCode(mapped);
      changed = true;
    }
  }
  return changed ? buffer.toString() : text;
}

/// Search variants of [query] under both scripts, deduplicated:
/// searching any variant finds the text whichever script the book
/// (or the query) is written in, so toggling 简繁 display never
/// makes content unsearchable. Integration: book search should
/// match a hit for any of these variants.
List<String> chineseSearchVariants(String query) {
  final variants = <String>{
    query,
    convertChineseText(query, ChineseConversion.simplifiedToTraditional),
    convertChineseText(query, ChineseConversion.traditionalToSimplified),
  };
  return variants.toList();
}
