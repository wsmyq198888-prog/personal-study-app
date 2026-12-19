import Foundation
import GRDB

// MARK: - 阶段2·内容可信：五级知识点树 / 候选ID分类 / 纠偏反哺 / 待核验
//
// 决策（大哥 2026-12-19）：课标通用主树 + 教辅/教材映射，节点 ID 稳定不变。
// 五级：学科 → 模块 → 单元 → 知识点 → 考点。AI 只能从本地召回的候选 ID 里选，
// 无合适返回 unmatched 进待归类，绝不乱建正式节点；程序侧再校验 ID 存在。

/// 内容核验状态：AI 自动入库默认待核验，用户确认或复习独立做对转已确认，
/// 用户校正后标已纠错。统计/简报把待核验单列，不污染掌握度。
enum VerifyStatus: String, CaseIterable, Codable {
    case pending = "待核验"
    case confirmed = "已确认"
    case corrected = "已纠错"
}

enum QuestionTypeOptions {
    static let all = ["选择题", "填空题", "解答题", "计算题", "证明题", "实验题",
                      "阅读理解", "完形填空", "作文", "翻译", "简答题", "作图题", "其他"]
    static func normalized(_ raw: String?) -> String {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return all.contains(value) ? value : ""
    }
}

/// 知识点树节点（knowledge_nodes）。预置骨架 isPreset=1，种子幂等写入。
struct KnowledgeNode: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "knowledge_nodes"
    var id: String = ""
    var parentId: String = ""
    var subjectRaw: String = ""
    var level: Int = 1          // 1学科 2模块 3单元 4知识点 5考点
    var name: String = ""
    var keywords: String = ""   // 逗号分隔，本地召回用
    var sortOrder: Int = 0
    var isPreset: Int = 1
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    var keywordList: [String] {
        keywords.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }
}

/// 用户纠偏记录（correction_records）：改科目/知识点/错因/题型/难度/题干/答案/解析时落一条，
/// 相似题分类时把最近案例喂回提示词反哺。只记摘要，不记完整图片。
struct CorrectionRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "correction_records"
    var id: String = UUID().uuidString
    var entityKind: String = ""   // mistake / bank / knowledge
    var entityId: String = ""
    var field: String = ""        // 科目/知识点/错因/题型/难度/题干/答案/解析/主考点
    var oldValue: String = ""
    var newValue: String = ""
    var questionSummary: String = ""
    var subjectRaw: String = ""
    var createdAt: Date = Date()
}

/// 批量重分类预览项：先预览、用户确认后才落库，绝不静默批量改。
struct ReclassifyProposal: Identifiable, Equatable {
    var id: String { entityKind + "|" + entityId }
    var entityKind: String        // mistake / bank
    var entityId: String
    var questionSummary: String
    var subjectRaw: String
    var primaryNodeId: String
    var primaryNodeName: String
    var secondaryNodeIds: [String]
}

enum KnowledgeTree {

    // MARK: 种子骨架（六科高中课标通用版，ID 固定）
    //
    // DSL 每行一个节点：S 学科 / M 模块 / U 单元 / P 知识点 / E 考点。
    // 考点 ID = 单元ID.考点slug（如 math.func.quad.max），父节点是所属知识点。
    static let seedDSL = """
    S math 数学
    M func 函数与导数
    U quad 二次函数
    P extremum 二次函数最值 | 二次函数,最值,顶点
    E max 顶点与最值 | 顶点,最值,最大值,最小值,对称轴
    E range 值域与单调区间 | 值域,单调区间,单调性,定义域
    P graph 二次函数图像与性质 | 二次函数,图像,抛物线
    E axis 对称轴与开口 | 对称轴,开口,抛物线,顶点坐标
    E root 零点与方程根的分布 | 零点,根的分布,判别式,交点
    U exp-log 指数函数与对数函数
    P exp 指数函数 | 指数函数,指数,幂
    E exp-graph 指数函数图像与性质 | 指数函数,单调,底数,图像
    E exp-eq 指数方程与不等式 | 指数方程,指数不等式,换元
    P log 对数与对数函数 | 对数,对数函数,log
    E log-calc 对数运算 | 对数运算,换底,lg,ln
    E log-graph 对数函数图像与定义域 | 对数函数,定义域,真数,单调
    U trig 三角函数
    P trig-basic 三角函数定义与诱导公式 | 三角,sin,cos,tan
    E induce 诱导公式 | 诱导公式,奇变偶不变,符号看象限
    E identity 同角三角函数关系 | 同角,平方关系,商数关系
    P trig-graph 三角函数图像与性质 | 三角函数,图像,周期
    E period 周期与最值 | 周期,振幅,最值,相位
    E transform 图像变换 | 平移,伸缩,相位,初相
    U derivative 导数及其应用
    P deriv-calc 导数概念与运算 | 导数,求导,切线
    E tangent 切线方程 | 切线,斜率,导数,切点
    E deriv-rule 求导法则 | 求导,复合函数,乘积,商
    P deriv-app 导数应用 | 单调,极值,最值
    E monotone 利用导数判断单调性 | 导数,单调区间,增函数,减函数
    E extreme 极值与最值 | 极值,最值,导数,驻点
    M geom 几何与向量
    U vector 平面向量
    P vec-basic 向量概念与运算 | 向量,加法,减法
    E vec-linear 线性运算与共线 | 共线,线性表示,基底,向量
    E vec-coord 坐标运算 | 坐标,向量,模长,中点
    P vec-dot 数量积 | 数量积,点乘,夹角
    E dot-angle 夹角与垂直 | 夹角,垂直,数量积,cos
    E dot-proj 投影与模长 | 投影,模,数量积
    U solid 立体几何
    P solid-basic 空间几何体 | 棱柱,棱锥,球,体积
    E volume 表面积与体积 | 体积,表面积,球,圆锥,圆柱
    E section 截面与展开图 | 截面,展开图,三视图
    P solid-pos 点线面位置关系 | 平行,垂直,异面
    E parallel 线面平行与面面平行 | 平行,判定,性质,线面
    E perpendicular 线面垂直与二面角 | 垂直,二面角,线面角,判定
    U analytic 解析几何
    P line 直线与圆 | 直线,圆,斜率
    E line-eq 直线方程与位置关系 | 直线方程,斜率,平行,垂直,距离
    E circle 圆的方程与弦长 | 圆,弦长,圆心,半径,相切
    P conic 圆锥曲线 | 椭圆,双曲线,抛物线
    E ellipse 椭圆性质 | 椭圆,焦点,离心率,长轴
    E parabola 抛物线与双曲线 | 抛物线,双曲线,准线,渐近线,离心率
    M alg 代数与数列
    U set-ineq 集合与不等式
    P set 集合与常用逻辑用语 | 集合,交集,并集
    E set-op 集合运算 | 交集,并集,补集,子集,空集
    E logic 充分必要条件 | 充分,必要,充要,命题,逆否
    P ineq 不等式 | 不等式,均值,解集
    E quad-ineq 一元二次不等式 | 一元二次不等式,解集,判别式
    E amgm 基本不等式 | 基本不等式,均值,最值,等号
    U sequence 数列
    P arith 等差数列 | 等差,公差,通项
    E arith-term 通项与求和 | 等差,通项,前n项和,公差
    E arith-prop 等差性质 | 等差,中项,性质,下标
    P geo 等比数列 | 等比,公比,通项
    E geo-term 通项与求和 | 等比,通项,前n项和,公比
    E seq-sum 数列求和方法 | 裂项,错位相减,分组求和,倒序
    M prob 概率与统计
    U prob-basic 概率
    P prob-model 随机事件与概率 | 概率,事件,古典概型
    E classical 古典概型 | 古典概型,等可能,概率,样本空间
    E conditional 条件概率与独立事件 | 条件概率,独立,乘法公式
    P random-var 随机变量与分布 | 分布列,期望,方差
    E binomial 二项分布 | 二项分布,独立重复,期望
    E expectation 期望与方差 | 期望,方差,分布列,均值
    U stat 统计
    P stat-data 数据分析 | 平均数,中位数,方差
    E stat-num 数字特征 | 平均数,中位数,众数,方差,标准差,百分位数
    E stat-chart 统计图表 | 直方图,频率,折线图,扇形图
    P stat-infer 统计推断 | 回归,相关,独立性检验
    E regression 线性回归 | 回归方程,相关系数,最小二乘,散点图
    E independence 独立性检验 | 独立性检验,卡方,列联表
    S chinese 语文
    M read 现代文阅读
    U info-read 信息类文本阅读
    P info-understand 理解与筛选信息 | 信息,筛选,概括
    E info-filter 筛选整合信息 | 筛选,整合,信息,依据,原文
    E info-infer 推断与评价 | 推断,评价,观点,论证
    P info-structure 论证结构与方法 | 论证,结构,论据
    E argue-method 论证方法辨析 | 举例论证,对比论证,比喻论证,引用
    E argue-logic 论证逻辑与思路 | 论证思路,逻辑,层次,中心论点
    U lit-read 文学类文本阅读
    P novel 小说阅读 | 小说,人物,情节
    E character 人物形象分析 | 人物形象,性格,描写,塑造
    E plot 情节结构与作用 | 情节,结构,伏笔,悬念,作用
    P prose 散文阅读 | 散文,情感,线索
    E prose-emotion 情感主旨概括 | 主旨,情感,中心,作者
    E prose-skill 表现手法赏析 | 借景抒情,托物言志,象征,对比,衬托
    M classic 古诗文阅读
    U classical 文言文阅读
    P classical-word 文言实词虚词 | 文言,实词,虚词
    E content-word 实词推断 | 实词,通假,古今异义,一词多义,词类活用
    E function-word 虚词用法 | 虚词,之,其,而,以,于,乃
    P classical-trans 文言翻译与理解 | 翻译,断句,理解
    E translate 句子翻译 | 翻译,信达雅,留删换调补
    E break-sentence 文言断句 | 断句,句读,停顿
    U poem 古诗词鉴赏
    P poem-image 意象意境 | 意象,意境,画面
    E imagery 意象分析 | 意象,意境,画面,氛围
    E emotion 思想感情 | 感情,情感,抒发,诗人
    P poem-skill 表达技巧 | 修辞,手法,炼字
    E rhetoric 修辞手法赏析 | 比喻,拟人,夸张,用典,对偶,借代
    E refine-word 炼字炼句 | 炼字,诗眼,动词,形容词
    M lang 语言文字运用
    U lang-basic 语言基础
    P idiom 成语与词语运用 | 成语,词语,语境
    E idiom-use 成语辨析 | 成语,望文生义,褒贬,对象,语境
    E word-choose 词语选用 | 近义词,辨析,搭配,语境
    P sentence 病句与标点 | 病句,标点,语序
    E sick-sentence 病句辨析修改 | 病句,成分残缺,搭配不当,语序,歧义
    E punctuation 标点符号运用 | 标点,引号,顿号,分号,书名号
    U lang-express 语言表达
    P coherence 衔接连贯与补写 | 衔接,连贯,补写
    E fill-blank 语句补写 | 补写,上下文,逻辑,衔接
    E reorder 语句排序 | 排序,顺序,逻辑,关联词
    P compress 压缩语段与仿写 | 概括,仿写,压缩
    E summary 概括主要内容 | 概括,压缩,主要内容,新闻
    E imitate 仿写与修辞运用 | 仿写,句式,修辞,照应
    M write 写作
    U essay 议论文写作
    P essay-idea 审题立意 | 审题,立意,材料
    E topic 审题与立意角度 | 审题,立意,材料作文,核心,角度
    E thesis 中心论点确立 | 论点,中心,观点,鲜明
    P essay-structure 结构与论证 | 结构,论证,分论点
    E structure 段落结构安排 | 结构,总分总,递进,并列,分论点
    E evidence 论据运用 | 论据,事例,名言,素材,分析
    U narrative 记叙文与应用文
    P narrative 记叙文写作 | 记叙,细节,情感
    E detail 细节描写 | 细节,描写,人物,场景
    E narrative-structure 叙事结构与线索 | 线索,倒叙,插叙,首尾呼应
    P practical 应用文写作 | 书信,演讲稿,倡议书
    E format 应用文格式 | 格式,称呼,落款,标题,演讲稿
    E purpose 交际目的与语体 | 语体,对象,目的,得体
    S english 英语
    M grammar 词汇与语法
    U vocab 词汇
    P vocab-basic 核心词汇理解 | 单词,词义,语境
    E word-meaning 词义辨析 | 词义,辨析,语境,熟词生义
    E collocation 固定搭配 | 搭配,短语,介词,动词短语
    P word-form 词形变化 | 词性,派生,后缀
    E derivation 派生词与词性转换 | 后缀,前缀,词性,名词,形容词,副词
    E spelling 拼写与词形填空 | 拼写,词形,语法填空
    U grammar-basic 语法基础
    P tense 时态语态 | 时态,语态,完成时
    E tense-choose 时态选择 | 时态,现在完成,过去完成,将来,标志词
    E passive 被动语态 | 被动语态,be done,语态
    P clause 从句 | 从句,定语,状语
    E attributive 定语从句 | 定语从句,关系代词,which,that,whose
    E noun-clause 名词性从句 | 主语从句,宾语从句,表语从句,what,whether
    U grammar-adv 语法进阶
    P nonfinite 非谓语动词 | 非谓语,分词,不定式
    E participle 分词作状语定语 | 现在分词,过去分词,doing,done,状语
    E infinitive 不定式与动名词 | 不定式,to do,动名词,doing,目的
    P special 特殊句式 | 倒装,强调,虚拟
    E inversion 倒装与强调句 | 倒装,强调句,it is that,never,only
    E subjunctive 虚拟语气 | 虚拟语气,if,were,would,建议
    M read-en 阅读理解
    U read-skill 阅读技能
    P detail-read 细节理解 | 细节,定位,原文
    E detail-locate 细节定位与比对 | 细节,定位,原文,同义替换,排除
    E inference 推理判断 | 推理,推断,imply,infer,作者态度
    P main-read 主旨与结构 | 主旨,大意,标题
    E main-idea 主旨大意与标题 | 主旨,大意,标题,中心,main idea
    E word-guess 词义猜测 | 猜测词义,上下文,生词,指代
    U cloze 完形填空
    P cloze-logic 完形逻辑与语境 | 完形,语境,逻辑
    E cloze-context 上下文线索 | 完形,上下文,线索,语境,逻辑
    E cloze-collocation 完形搭配辨析 | 完形,搭配,近义词,辨析
    P seven-choose 七选五 | 七选五,段落,衔接
    E seven-logic 段落逻辑衔接 | 七选五,衔接,代词,逻辑,过渡
    E seven-structure 篇章结构 | 七选五,结构,主题句,段落
    M write-en 写作表达
    U practical-write 应用文写作
    P letter 书信邮件 | 书信,邮件,邀请
    E letter-format 书信格式与要点 | 书信,格式,要点,邀请信,感谢信,申请信
    E letter-lang 书信语言得体性 | 得体,礼貌,句式,连接词
    P notice 通知与报道 | 通知,报道,活动
    E notice-write 通知报道写作 | 通知,报道,时间地点,活动
    E summary-write 概要写作 | 概要,summary,概括,缩写
    U continuation 读后续写
    P cont-plot 情节构思 | 续写,情节,故事
    E cont-logic 情节逻辑与衔接 | 续写,情节,衔接,伏笔,合理
    E cont-emotion 情感与主题升华 | 续写,情感,主题,升华,结尾
    P cont-lang 续写语言 | 描写,动作,心理
    E cont-describe 动作心理描写 | 动作描写,心理描写,神态,细节
    E cont-sentence 高级句式运用 | 句式,分词,倒装,强调,独立主格
    M listen 听力与口语
    U listening 听力理解
    P listen-detail 听力细节 | 听力,细节,数字
    E listen-num 数字时间地点 | 听力,数字,时间,地点,价格
    E listen-infer 听力推理与态度 | 听力,推理,态度,意图,语气
    P listen-main 听力主旨 | 听力,主旨,对话
    E listen-topic 话题主旨判断 | 听力,话题,主旨,对话,独白
    E listen-action 行动计划判断 | 听力,计划,将要,决定,行动
    U speaking 口语表达
    P speak-basic 日常口语 | 口语,表达,对话
    E speak-daily 日常交际表达 | 口语,交际,问候,请求,建议
    E speak-opinion 观点表达 | 口语,观点,理由,同意,反对
    P pronunciation 语音语调 | 发音,重音,语调
    E stress 重音与连读 | 重音,连读,弱读,发音
    E intonation 语调与节奏 | 语调,升调,降调,节奏
    S physics 物理
    M mech 力学
    U kinematics 运动学
    P uniform 匀变速直线运动 | 匀变速,加速度,位移
    E kinematics-formula 运动学公式应用 | 位移,速度,加速度,匀变速,公式
    E graph-vt 图像分析 | v-t图,x-t图,图像,斜率,面积
    P projectile 抛体运动 | 平抛,斜抛,自由落体
    E free-fall 自由落体与竖直上抛 | 自由落体,重力加速度,竖直上抛
    E flat-throw 平抛运动分解 | 平抛,水平,竖直,分解,射程
    U dynamics 牛顿运动定律
    P force 受力分析 | 受力,摩擦力,弹力
    E friction 摩擦力分析 | 摩擦力,静摩擦,滑动摩擦,方向
    E force-decompose 力的合成与分解 | 合成,分解,平行四边形,正交分解
    P newton 牛顿定律应用 | 牛顿,加速度,合力
    E newton-second 牛顿第二定律 | 牛顿第二定律,F=ma,加速度,合外力
    E over-weight 超重失重与连接体 | 超重,失重,连接体,整体法,隔离法
    U energy 动量与能量
    P work-energy 功与机械能 | 功,动能,势能
    E kinetic-theorem 动能定理 | 动能定理,功,动能,合外力做功
    E mech-energy 机械能守恒 | 机械能守恒,重力势能,弹性势能
    P momentum 动量 | 动量,冲量,碰撞
    E momentum-conserve 动量守恒 | 动量守恒,碰撞,系统,内力
    E impulse 动量定理 | 动量定理,冲量,平均作用力
    U circular 圆周运动与万有引力
    P circular 圆周运动 | 圆周,向心力,角速度
    E centripetal 向心力分析 | 向心力,圆周,线速度,角速度,周期
    E circular-critical 圆周运动临界问题 | 临界,绳,杆,最高点,圆周
    P gravity 万有引力与航天 | 万有引力,卫星,轨道
    E satellite 卫星运行规律 | 卫星,轨道,周期,线速度,向心
    E cosmic-velocity 宇宙速度与变轨 | 第一宇宙速度,变轨,离心,向心运动
    M em 电磁学
    U electric-field 静电场
    P field-basic 电场性质 | 电场,电场强度,电势
    E field-strength 电场强度与电场线 | 电场强度,电场线,点电荷,叠加
    E potential 电势与电势能 | 电势,电势能,等势面,电势差
    P charged-particle 带电粒子在电场中 | 带电粒子,偏转,加速
    E accelerate 电场加速 | 加速,动能定理,电场力做功,电压
    E deflect 电场偏转 | 偏转,类平抛,侧移,偏转角
    U circuit 恒定电流
    P circuit-basic 电路基本规律 | 电流,电压,电阻
    E ohm 欧姆定律与串并联 | 欧姆定律,串联,并联,电阻,分压,分流
    E power 电功与电功率 | 电功率,焦耳定律,发热,额定功率
    P circuit-app 闭合电路与实验 | 电动势,内阻,测量
    E closed-circuit 闭合电路欧姆定律 | 电动势,内阻,路端电压,闭合电路
    E measure-resistance 电阻测量实验 | 伏安法,测电阻,电流表,电压表,误差
    U magnetic 磁场与电磁感应
    P magnetic-field 磁场与洛伦兹力 | 磁场,洛伦兹力,安培力
    E ampere 安培力 | 安培力,通电导线,磁场,左手定则
    E lorentz 洛伦兹力与圆周运动 | 洛伦兹力,半径,周期,磁偏转
    P induction 电磁感应 | 磁通量,感应电动势,楞次
    E lenz 楞次定律与感应电流方向 | 楞次定律,磁通量,感应电流,阻碍
    E faraday 法拉第电磁感应定律 | 感应电动势,磁通量变化率,切割磁感线
    M thermo 热学光学近代
    U thermal 热学
    P gas 气体与热力学定律 | 气体,压强,温度
    E gas-law 理想气体状态方程 | 理想气体,压强,体积,温度,等温,等压
    E thermo-law 热力学第一定律 | 内能,做功,吸热,热力学第一定律
    P molecular 分子动理论 | 分子,布朗运动,内能
    E molecular-motion 分子热运动 | 布朗运动,扩散,分子力,平均动能
    E solid-liquid 固体液体性质 | 晶体,非晶体,表面张力,液晶
    U optics 光学
    P geometric-optics 几何光学 | 折射,反射,全反射
    E refraction 折射定律与全反射 | 折射率,入射角,全反射,临界角
    E lens 透镜成像 | 透镜,焦距,成像,物距,像距
    P wave-optics 波动光学 | 干涉,衍射,偏振
    E interference 光的干涉与衍射 | 干涉,双缝,条纹,衍射,波长
    E spectrum 光谱与电磁波 | 光谱,电磁波,频率,波长
    U modern 近代物理
    P photoelectric 光电效应 | 光电,光子,逸出功
    E photoelectric-eq 光电效应方程 | 光电效应,逸出功,截止频率,光电子
    E wave-particle 波粒二象性 | 德布罗意,物质波,光子,波粒
    P atom 原子结构与原子核 | 原子,能级,衰变
    E energy-level 能级跃迁 | 能级,跃迁,光谱,玻尔,基态
    E nuclear 原子核与衰变 | 衰变,半衰期,核反应,结合能,质能
    M experiment-phy 物理实验
    U mech-exp 力学实验
    P measure 测量与仪器 | 游标卡尺,螺旋测微器,误差
    E vernier 游标卡尺与螺旋测微器 | 游标卡尺,螺旋测微器,读数,精度
    E error 误差分析 | 误差,系统误差,偶然误差,有效数字
    P mech-exp-design 力学实验设计 | 打点计时器,纸带,验证
    E ticker 打点计时器与纸带处理 | 打点计时器,纸带,加速度,逐差法
    E verify-law 验证牛顿定律与机械能 | 验证,牛顿第二定律,机械能守恒,实验
    U elec-exp 电学实验
    P elec-measure 电表改装与测量 | 电表,改装,量程
    E meter 改装电表 | 电流表改装,电压表,分流,分压,量程
    E multimeter 多用电表使用 | 多用电表,欧姆挡,调零,读数
    P elec-design 电学实验设计 | 电路设计,器材选择
    E circuit-design 电路与器材选择 | 限流,分压,滑动变阻器,器材,安全
    E data-process 图像法处理数据 | 图像法,斜率,截距,描点,拟合
    S chemistry 化学
    M basic-chem 基本概念与理论
    U matter 物质的量与分类
    P mole 物质的量 | 物质的量,摩尔,阿伏伽德罗
    E mole-calc 物质的量计算 | 摩尔质量,气体摩尔体积,物质的量浓度,NA
    E solution-conc 溶液浓度与配制 | 浓度,配制,容量瓶,稀释,溶质
    P classify 物质分类与分散系 | 分类,胶体,电解质
    E electrolyte 电解质与非电解质 | 电解质,非电解质,电离,导电
    E colloid 胶体与分散系 | 胶体,丁达尔,分散系,溶液,浊液
    U reaction 化学反应与能量
    P redox 氧化还原反应 | 氧化,还原,化合价
    E redox-judge 氧化剂还原剂判断 | 氧化剂,还原剂,化合价,电子转移,被氧化
    E redox-balance 氧化还原方程式配平 | 配平,电子守恒,氧化还原,方程式
    P ion 离子反应 | 离子,离子方程式,共存
    E ion-equation 离子方程式书写 | 离子方程式,拆分,沉淀,气体,弱电解质
    E ion-coexist 离子共存 | 离子共存,沉淀,气体,弱酸,水解
    U equilibrium 化学平衡与电离平衡
    P chem-equilibrium 化学平衡 | 平衡,勒夏特列,转化率
    E equilibrium-move 平衡移动判断 | 平衡移动,浓度,温度,压强,勒夏特列
    E equilibrium-calc 平衡常数计算 | 平衡常数,K,转化率,三段式
    P solution-equilibrium 水溶液中的离子平衡 | 电离,水解,酸碱
    E weak-electrolyte 弱电解质电离平衡 | 弱酸,弱碱,电离平衡,电离常数
    E hydrolysis 盐类水解与酸碱性 | 水解,酸碱性,pH,盐溶液,促进抑制
    U electrochem 电化学与反应热
    P electrochem 原电池与电解池 | 原电池,电解,电极
    E galvanic 原电池原理 | 原电池,负极,正极,氧化,还原,盐桥
    E electrolytic 电解原理与应用 | 电解池,阳极,阴极,电镀,氯碱
    P thermo-chem 反应热与盖斯定律 | 焓变,盖斯,燃烧热
    E enthalpy 热化学方程式 | 焓变,热化学方程式,状态,燃烧热,中和热
    E hess 盖斯定律计算 | 盖斯定律,焓变,叠加,反应热
    M element 元素化合物
    U metal 金属及其化合物
    P alkali-metal 钠镁铝铁 | 钠,铝,铁,氧化物
    E sodium 钠及其化合物 | 钠,过氧化钠,碳酸钠,碳酸氢钠,焰色
    E iron 铁及其化合物 | 铁,亚铁,三价铁,氢氧化铁,检验
    P metal-prop 金属性质与合金 | 金属,合金,冶炼
    E aluminum 铝及其化合物 | 铝,氧化铝,氢氧化铝,两性,铝热
    E metal-smelt 金属冶炼与防护 | 冶炼,电解,热还原,腐蚀,防护
    U nonmetal 非金属及其化合物
    P halogen 氯溴碘与硫 | 氯气,硫,二氧化硫
    E chlorine 氯气与含氯化合物 | 氯气,漂白,次氯酸,氯化氢,检验
    E sulfur 硫及其化合物 | 二氧化硫,硫酸,浓硫酸,品红,还原性
    P nitrogen-carbon 氮与碳硅 | 氮,氨,硝酸,硅
    E ammonia 氨与铵盐硝酸 | 氨气,铵盐,硝酸,喷泉,浓硝酸
    E carbon-silicon 碳硅及其化合物 | 二氧化碳,碳酸盐,二氧化硅,硅酸盐
    M organic 有机化学
    U hydrocarbon 烃
    P alkane 烷烃与同分异构 | 烷烃,甲烷,同分异构
    E isomer 同分异构体书写 | 同分异构,碳链,位置,官能团,数目
    E alkane-prop 烷烃性质与命名 | 烷烃,取代,命名,甲烷,燃烧
    P unsaturated 烯烃炔烃芳香烃 | 乙烯,乙炔,苯
    E ethylene 乙烯与加成反应 | 乙烯,加成,加聚,溴水,高锰酸钾
    E benzene 苯及其同系物 | 苯,取代,硝化,溴代,芳香
    U derivative 烃的衍生物
    P alcohol-phenol 醇酚醛 | 乙醇,苯酚,乙醛
    E ethanol 乙醇与氧化反应 | 乙醇,羟基,氧化,乙醛,消去,酯化
    E aldehyde 醛的性质与检验 | 乙醛,银镜,新制氢氧化铜,醛基,氧化
    P acid-ester 羧酸与酯 | 乙酸,酯化,水解
    E acetic 乙酸与酯化反应 | 乙酸,羧基,酯化,酸性,乙酸乙酯
    E ester 酯的水解与油脂 | 酯,水解,皂化,油脂,脂肪酸
    U organic-synthesis 有机合成与高分子
    P synthesis 有机合成路线 | 合成,官能团,转化
    E route 合成路线设计 | 合成路线,官能团转化,保护,逆合成
    E structure-infer 有机结构推断 | 结构推断,核磁,红外,分子式,官能团
    P polymer 高分子化合物 | 高分子,聚合,塑料
    E polymerization 加聚与缩聚 | 加聚,缩聚,单体,链节,聚合度
    E polymer-app 高分子材料应用 | 塑料,橡胶,纤维,降解,合成材料
    M experiment-chem 化学实验
    U exp-basic 实验基础
    P exp-safety 实验安全与仪器 | 安全,仪器,操作
    E safety 实验安全常识 | 安全,浓硫酸稀释,加热,闻气味,事故处理
    E apparatus 常见仪器使用 | 容量瓶,分液漏斗,冷凝管,蒸发皿,量筒
    P separation 物质分离提纯 | 过滤,蒸馏,萃取
    E separation-method 分离方法选择 | 过滤,蒸发,蒸馏,萃取,分液,结晶
    E purification 除杂与提纯 | 除杂,提纯,试剂,过量,顺序
    U exp-design 实验设计与探究
    P gas-exp 气体制备实验 | 制备,收集,尾气
    E gas-prepare 气体制备与收集 | 制备,发生装置,收集,干燥,尾气处理
    E gas-test 气体检验 | 检验,气体,石灰水,品红,湿润试纸
    P inquiry 探究实验设计 | 探究,变量,假设
    E variable 控制变量设计 | 控制变量,对比实验,假设,探究
    E evaluate 实验方案评价 | 评价,方案,误差,环保,可行性
    S biology 生物
    M cell 细胞与代谢
    U cell-basic 细胞结构与功能
    P cell-structure 细胞结构 | 细胞器,细胞膜,细胞核
    E organelle 细胞器功能 | 线粒体,叶绿体,核糖体,内质网,高尔基体,溶酶体
    E membrane 细胞膜结构与功能 | 细胞膜,流动镶嵌,磷脂,蛋白质,选择透过
    P cell-molecule 细胞中的分子 | 蛋白质,核酸,糖类
    E protein 蛋白质结构与功能 | 蛋白质,氨基酸,肽键,空间结构,变性
    E nucleic-acid 核酸与糖类脂质 | DNA,RNA,核苷酸,糖类,脂肪,磷脂
    U metabolism 细胞代谢
    P enzyme-atp 酶与ATP | 酶,ATP,催化
    E enzyme 酶的特性与影响因素 | 酶,活性,温度,pH,专一性,高效性
    E atp ATP结构与供能 | ATP,高能磷酸键,水解,合成,供能
    P respiration-photo 呼吸作用与光合作用 | 呼吸,光合,叶绿体
    E respiration 有氧呼吸过程 | 有氧呼吸,线粒体,丙酮酸,氧气,能量
    E photosynthesis 光合作用过程与影响因素 | 光合作用,光反应,暗反应,光照,二氧化碳,叶绿体
    U cell-life 细胞的生命历程
    P division 细胞增殖 | 有丝分裂,减数分裂,染色体
    E mitosis 有丝分裂过程 | 有丝分裂,染色体,纺锤体,赤道板,间期
    E meiosis 减数分裂与配子形成 | 减数分裂,同源染色体,联会,交叉互换,配子
    P differentiation 细胞分化衰老凋亡 | 分化,凋亡,癌变
    E totipotency 分化与全能性 | 分化,基因选择性表达,全能性,干细胞
    E apoptosis 衰老凋亡与癌变 | 衰老,凋亡,癌细胞,原癌基因,抑癌基因
    M gene 遗传与进化
    U heredity 遗传规律
    P mendel 孟德尔遗传定律 | 分离定律,自由组合,杂交
    E segregation 分离定律应用 | 分离定律,显性,隐性,测交,自交,性状分离
    E assortment 自由组合定律应用 | 自由组合,两对,配子,测交,比例
    P sex-linked 伴性遗传 | 伴性,色盲,性染色体
    E sex-inherit 伴性遗传判断 | 伴X,色盲,血友病,性别,遗传图谱
    E pedigree 系谱图分析 | 系谱,显隐性判断,基因型,概率
    U molecular-gene 基因的本质与表达
    P dna DNA结构与复制 | DNA,双螺旋,复制
    E dna-structure DNA双螺旋结构 | 双螺旋,碱基互补,氢键,反向平行
    E dna-replication DNA复制过程 | 半保留复制,解旋酶,DNA聚合酶,模板
    P expression 基因表达 | 转录,翻译,密码子
    E transcription 转录过程 | 转录,mRNA,RNA聚合酶,模板链
    E translation 翻译过程 | 翻译,核糖体,tRNA,密码子,氨基酸
    U variation 变异与进化
    P mutation 基因突变与染色体变异 | 突变,染色体,变异
    E gene-mutation 基因突变特点 | 基因突变,碱基对,镰状细胞,诱变
    E chromosome-var 染色体结构数目变异 | 染色体变异,缺失,重复,倒位,易位,多倍体
    P evolution 生物进化 | 自然选择,种群,基因频率
    E natural-selection 自然选择学说 | 自然选择,适者生存,变异,遗传
    E speciation 物种形成与隔离 | 生殖隔离,地理隔离,物种,基因频率,进化
    M eco 稳态与生态
    U homeostasis 人体稳态调节
    P neural 神经调节 | 神经元,反射,突触
    E reflex 反射弧与兴奋传导 | 反射弧,兴奋,神经纤维,电位,传导
    E synapse 突触传递 | 突触,神经递质,突触小泡,单向传递
    P hormone 激素调节与免疫 | 激素,血糖,免疫
    E blood-sugar 血糖调节 | 胰岛素,胰高血糖素,血糖,肝糖原
    E immunity 免疫调节 | 免疫,抗体,体液免疫,细胞免疫,抗原
    U plant 植物生命活动调节
    P auxin 植物激素 | 生长素,顶端优势
    E auxin-effect 生长素作用特点 | 生长素,两重性,顶端优势,向光性,浓度
    E other-hormone 其他植物激素 | 赤霉素,脱落酸,乙烯,细胞分裂素
    P plant-env 环境因素调节 | 光周期,温度,重力
    E photoperiod 光与温度对植物的影响 | 光周期,春化,开花,温度
    E gravity-response 重力与植物生长 | 重力,根向地,茎背地,生长素分布
    U ecology 生态系统
    P population 种群与群落 | 种群,群落,密度
    E population-growth 种群数量变化 | J型,S型,环境容纳量,K值,增长
    E community 群落结构与演替 | 群落,演替,物种丰富度,垂直结构,水平结构
    P ecosystem 生态系统功能 | 能量流动,物质循环,食物链
    E energy-flow 能量流动计算 | 能量流动,传递效率,食物链,营养级,生产者
    E carbon-cycle 碳循环与生态平衡 | 碳循环,二氧化碳,温室效应,生态平衡,分解者
    M biotech 生物技术与实验
    U bio-exp 生物实验
    P microscope 显微镜与观察实验 | 显微镜,观察,装片
    E microscope-use 显微镜使用与细胞观察 | 显微镜,放大倍数,物镜,目镜,装片
    E plasmolysis 质壁分离实验 | 质壁分离,复原,蔗糖溶液,原生质层
    P biochem-exp 生化鉴定实验 | 鉴定,试剂,颜色
    E substance-test 物质鉴定试剂 | 斐林试剂,双缩脲,苏丹III,碘液,还原糖,蛋白质
    E enzyme-exp 酶活性探究实验 | 酶活性,温度,pH,过氧化氢,淀粉酶,变量
    U biotech-basic 现代生物技术
    P fermentation 发酵工程 | 发酵,微生物,培养
    E microbial-culture 微生物培养与分离 | 培养基,无菌,接种,菌落,稀释涂布
    E fermentation-app 发酵应用 | 酵母菌,乳酸菌,醋酸菌,果酒,果醋,泡菜
    P gene-engineering 基因工程与细胞工程 | 基因工程,克隆,转基因
    E gene-tool 基因工程工具与步骤 | 限制酶,DNA连接酶,载体,目的基因,转化
    E cell-engineering 植物组织培养与动物细胞培养 | 组织培养,脱分化,再分化,动物细胞培养,克隆
    """

    // MARK: 种子解析与幂等写入

    static func seedNodes() -> [KnowledgeNode] {
        var nodes: [KnowledgeNode] = []
        var subjectCode = ""
        var subjectRaw = ""
        var moduleId = ""
        var unitId = ""
        var pointId = ""
        var order = 0
        for rawLine in seedDSL.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.count > 2 else { continue }
            let kind = String(line.prefix(1))
            let rest = String(line.dropFirst(2))
            let parts = rest.split(separator: "|", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let head = parts.first ?? ""
            let keywords = parts.count > 1 ? parts[1] : ""
            let headParts = head.split(separator: " ", maxSplits: 1).map(String.init)
            guard headParts.count == 2 else { continue }
            let slug = headParts[0]
            let name = headParts[1]
            order += 1
            var node = KnowledgeNode()
            node.sortOrder = order
            node.isPreset = 1
            node.keywords = keywords
            switch kind {
            case "S":
                subjectCode = slug
                subjectRaw = name
                node.id = slug
                node.parentId = ""
                node.level = 1
                node.name = name
                moduleId = ""; unitId = ""; pointId = ""
            case "M":
                moduleId = subjectCode + "." + slug
                node.id = moduleId
                node.parentId = subjectCode
                node.level = 2
                node.name = name
                unitId = ""; pointId = ""
            case "U":
                unitId = moduleId + "." + slug
                node.id = unitId
                node.parentId = moduleId
                node.level = 3
                node.name = name
                pointId = ""
            case "P":
                pointId = unitId + "." + slug
                node.id = pointId
                node.parentId = unitId
                node.level = 4
                node.name = name
            case "E":
                node.id = unitId + "." + slug
                node.parentId = pointId
                node.level = 5
                node.name = name
            default:
                continue
            }
            node.subjectRaw = subjectRaw
            if node.keywords.isEmpty { node.keywords = name }
            nodes.append(node)
        }
        return nodes
    }

    /// 幂等写入预置骨架：已存在的节点只刷新名称/关键词/层级（ID 不变），不删用户数据。
    static func ensureSeeded(writer: DatabaseWriter) {
        let seeds = seedNodes()
        try? writer.write { db in
            for seed in seeds {
                try db.execute(sql: """
                    INSERT INTO knowledge_nodes
                    (id, parentId, subjectRaw, level, name, keywords, sortOrder, isPreset, createdAt, updatedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                      parentId = excluded.parentId, subjectRaw = excluded.subjectRaw,
                      level = excluded.level, name = excluded.name,
                      keywords = excluded.keywords, sortOrder = excluded.sortOrder,
                      updatedAt = excluded.updatedAt
                    """, arguments: [seed.id, seed.parentId, seed.subjectRaw, seed.level,
                                     seed.name, seed.keywords, seed.sortOrder, Date(), Date()])
            }
        }
    }

    // MARK: 查询

    // 节点树启动后基本不变，缓存全表避免 pathText/候选召回反复全表读
    private static var cachedNodes: [KnowledgeNode]?
    private static let cacheLock = NSLock()

    static func allNodes(database: AppDatabase, subject: Subject? = nil) -> [KnowledgeNode] {
        cacheLock.lock()
        let cached = cachedNodes
        cacheLock.unlock()
        let all: [KnowledgeNode]
        if let cached, !cached.isEmpty {
            all = cached
        } else {
            all = (try? database.agentRead { db -> [KnowledgeNode] in
                try KnowledgeNode.fetchAll(db, sql: "SELECT * FROM knowledge_nodes ORDER BY sortOrder ASC")
            }) ?? []
            if !all.isEmpty {
                cacheLock.lock()
                cachedNodes = all
                cacheLock.unlock()
            }
        }
        guard let subject else { return all }
        return all.filter { $0.subjectRaw == subject.rawValue }
    }

    static func node(database: AppDatabase, id: String) -> KnowledgeNode? {
        guard !id.isEmpty else { return nil }
        return try? database.agentRead { db in try KnowledgeNode.fetchOne(db, key: id) }
    }

    static func nodeExists(database: AppDatabase, id: String) -> Bool {
        node(database: database, id: id) != nil
    }

    /// 学科 › 模块 › 单元 › 知识点 › 考点 全路径
    static func pathText(database: AppDatabase, nodeId: String) -> String {
        guard !nodeId.isEmpty else { return "待归类" }
        let nodes = allNodes(database: database)
        let byId = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var names: [String] = []
        var cursor = byId[nodeId]
        var guardCount = 0
        while let current = cursor, guardCount < 6 {
            names.insert(current.name, at: 0)
            cursor = current.parentId.isEmpty ? nil : byId[current.parentId]
            guardCount += 1
        }
        return names.isEmpty ? "待归类" : names.joined(separator: " › ")
    }

    static func examNodes(database: AppDatabase, subject: Subject) -> [KnowledgeNode] {
        allNodes(database: database, subject: subject).filter { $0.level == 5 }
    }

    // MARK: 本地召回候选（关键词 + 知识点名 + 科目过滤，top20）

    static func score(node: KnowledgeNode, haystack: String, knowledgePoints: [String]) -> Int {
        var value = 0
        if !node.name.isEmpty && haystack.contains(node.name) { value += 6 }
        for keyword in node.keywordList where keyword.count >= 2 && haystack.contains(keyword) {
            value += 3
        }
        for point in knowledgePoints {
            let trimmed = point.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed == node.name { value += 8 }
            else if node.name.contains(trimmed) || trimmed.contains(node.name) { value += 4 }
            for keyword in node.keywordList where trimmed.contains(keyword) || keyword.contains(trimmed) {
                value += 2
                break
            }
        }
        return value
    }

    /// 分类前本地召回：只给 AI top20 个考点候选，AI 只能从中选 ID。
    /// 无关键词命中时给该科前 20 个核心考点兜底，AI 仍可返回 unmatched。
    static func candidates(database: AppDatabase, subject: Subject, text: String,
                           knowledgePoints: [String] = [], limit: Int = 20) -> [KnowledgeNode] {
        let exams = examNodes(database: database, subject: subject)
        let haystack = text + " " + knowledgePoints.joined(separator: " ")
        let scored = exams.map { (node: $0, score: score(node: $0, haystack: haystack, knowledgePoints: knowledgePoints)) }
            .filter { $0.score > 0 }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.node.sortOrder < $1.node.sortOrder }
        if scored.isEmpty {
            return Array(exams.prefix(max(1, limit)))
        }
        return Array(scored.prefix(max(1, limit)).map { $0.node })
    }

    static func candidatePromptText(database: AppDatabase, candidates: [KnowledgeNode]) -> String {
        candidates.map { node in
            "\(node.id) \(pathText(database: database, nodeId: node.id))"
        }.joined(separator: "\n")
    }

    /// 业务校验：主/次考点 ID 必须在候选集内且真实存在，次考点 ≤3、去重、不与主考点重复。
    /// 校验不过的主考点一律降为 unmatched（空），不乱挂。
    static func validated(database: AppDatabase, primary: String?, secondary: [String],
                          candidates: [KnowledgeNode]) -> (primary: String, secondary: [String]) {
        let candidateIds = Set(candidates.map { $0.id })
        let primaryId = (primary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidateIds.contains(primaryId), nodeExists(database: database, id: primaryId) else {
            return ("", [])
        }
        var seen: Set<String> = [primaryId]
        var result: [String] = []
        for raw in secondary {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidateIds.contains(id), !seen.contains(id),
                  nodeExists(database: database, id: id) else { continue }
            seen.insert(id)
            result.append(id)
            if result.count >= 3 { break }
        }
        return (primaryId, result)
    }

    /// 纯本地匹配（切题/批量重分类用，不烧 AI 额度）：命中分达阈值才挂，否则待归类。
    static func localMatch(database: AppDatabase, subject: Subject, text: String,
                           knowledgePoints: [String] = [])
        -> (primary: String, secondary: [String], score: Int) {
        let exams = examNodes(database: database, subject: subject)
        let haystack = text + " " + knowledgePoints.joined(separator: " ")
        let scored = exams.map { (node: $0, score: score(node: $0, haystack: haystack, knowledgePoints: knowledgePoints)) }
            .filter { $0.score >= 3 }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.node.sortOrder < $1.node.sortOrder }
        guard let top = scored.first else { return ("", [], 0) }
        let secondary = Array(scored.dropFirst().prefix(3).map { $0.node.id })
        return (top.node.id, secondary, top.score)
    }

    /// 教辅/知识库映射：按文本找最贴合的单元/知识点/考点节点（level≥3）。
    static func localMapNode(database: AppDatabase, subject: Subject, text: String,
                             knowledgePoints: [String] = []) -> String {
        let nodes = allNodes(database: database, subject: subject).filter { $0.level >= 3 }
        let haystack = text + " " + knowledgePoints.joined(separator: " ")
        let best = nodes.map { (node: $0, score: score(node: $0, haystack: haystack, knowledgePoints: knowledgePoints)) }
            .filter { $0.score >= 3 }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.node.level > $1.node.level }
            .first
        return best?.node.id ?? ""
    }

    // MARK: 纠偏记录与反哺

    static func recordCorrection(database: AppDatabase, entityKind: String, entityId: String,
                                 field: String, oldValue: String, newValue: String,
                                 questionSummary: String, subjectRaw: String) {
        let oldTrimmed = oldValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTrimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard oldTrimmed != newTrimmed else { return }
        var record = CorrectionRecord()
        record.entityKind = entityKind
        record.entityId = entityId
        record.field = field
        record.oldValue = String(oldTrimmed.prefix(200))
        record.newValue = String(newTrimmed.prefix(200))
        record.questionSummary = String(questionSummary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        record.subjectRaw = subjectRaw
        _ = try? database.agentWrite { db in try record.insert(db) }
    }

    /// 纠偏案例进分类提示词（S07 相似样本检索）：同科最近 50 条里按与当前题的
    /// 相似度+字段权重取 top limit，同分按时间新优先；无当前题文本时退回最近案例。
    static func correctionsPrompt(database: AppDatabase, subject: Subject, limit: Int = 5,
                                  queryText: String = "") -> String {
        let records: [CorrectionRecord] = (try? database.agentRead { db in
            try CorrectionRecord.fetchAll(
                db,
                sql: "SELECT * FROM correction_records WHERE subjectRaw = ? ORDER BY createdAt DESC LIMIT 50",
                arguments: [subject.rawValue])
        }) ?? []
        guard !records.isEmpty else { return "" }
        let query = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let ranked: [CorrectionRecord]
        if query.isEmpty {
            ranked = Array(records.prefix(max(1, limit)))
        } else {
            ranked = Array(records.enumerated().sorted { lhs, rhs in
                let ls = ClassifyCore.similarity(query: query, summary: lhs.element.questionSummary, field: lhs.element.field)
                let rs = ClassifyCore.similarity(query: query, summary: rhs.element.questionSummary, field: rhs.element.field)
                return ls != rs ? ls > rs : lhs.offset < rhs.offset
            }.prefix(max(1, limit)).map { $0.element })
        }
        let lines = ranked.map { record in
            "- 题「\(record.questionSummary)」的\(record.field)：用户把「\(record.oldValue)」改成了「\(record.newValue)」"
        }
        return "【用户纠偏案例（与本题最相似的在前），同类题优先照此习惯，不得覆盖用户已确认的结果】\n"
            + lines.joined(separator: "\n")
    }

    /// S07 某实体被用户纠正过的字段集：重新分析时这些字段不得被 AI 覆盖。
    static func correctedFields(database: AppDatabase, entityKind: String, entityId: String) -> Set<String> {
        let fields: [String] = (try? database.agentRead { db in
            try String.fetchAll(db, sql: """
                SELECT DISTINCT field FROM correction_records WHERE entityKind = ? AND entityId = ?
                """, arguments: [entityKind, entityId])
        }) ?? []
        return Set(fields)
    }

    /// S07 修改历史：某实体最近纠正记录（详情页展示）。
    static func corrections(database: AppDatabase, entityKind: String, entityId: String,
                            limit: Int = 10) -> [CorrectionRecord] {
        (try? database.agentRead { db in
            try CorrectionRecord.fetchAll(db, sql: """
                SELECT * FROM correction_records WHERE entityKind = ? AND entityId = ?
                ORDER BY createdAt DESC LIMIT ?
                """, arguments: [entityKind, entityId, max(1, limit)])
        }) ?? []
    }

    static func correctionCount(database: AppDatabase) -> Int {
        (try? database.agentRead { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM correction_records") ?? 0
        }) ?? 0
    }

    // MARK: 待核验 / 待归类统计（简报与列表区分，不污染掌握度）

    static func pendingCounts(database: AppDatabase)
        -> (mistakes: Int, bank: Int, knowledge: Int, unmatched: Int) {
        func count(_ sql: String) -> Int {
            (try? database.agentRead { db in try Int.fetchOne(db, sql: sql) ?? 0 }) ?? 0
        }
        return (
            mistakes: count("SELECT COUNT(*) FROM mistakes WHERE verifyStatus = '待核验'"),
            bank: count("SELECT COUNT(*) FROM question_bank WHERE verifyStatus = '待核验'"),
            knowledge: count("SELECT COUNT(*) FROM knowledge_base WHERE verifyStatus = '待核验'"),
            unmatched: count("SELECT COUNT(*) FROM mistakes WHERE primaryNodeId = '' OR classifyState IN ('待归类', '未确定')")
                + count("SELECT COUNT(*) FROM question_bank WHERE primaryNodeId = ''")
        )
    }

    // MARK: 批量重分类（预览 → 确认 → 落库）

    static func reclassifyPreview(database: AppDatabase, limit: Int = 50) -> [ReclassifyProposal] {
        var proposals: [ReclassifyProposal] = []
        let mistakes: [Mistake] = (try? database.agentRead { db in
            try Mistake.fetchAll(db, sql: "SELECT * FROM mistakes WHERE primaryNodeId = '' ORDER BY createdAt DESC LIMIT ?",
                                 arguments: [max(1, limit)])
        }) ?? []
        for mistake in mistakes {
            let match = localMatch(database: database, subject: mistake.subject,
                                   text: mistake.questionText + " " + mistake.chapter,
                                   knowledgePoints: mistake.knowledgePoints)
            guard !match.primary.isEmpty else { continue }
            proposals.append(ReclassifyProposal(
                entityKind: "mistake", entityId: mistake.id,
                questionSummary: String(mistake.questionText.prefix(60)),
                subjectRaw: mistake.subjectRaw,
                primaryNodeId: match.primary,
                primaryNodeName: node(database: database, id: match.primary)?.name ?? match.primary,
                secondaryNodeIds: match.secondary))
        }
        let bank: [BankQuestion] = (try? database.agentRead { db in
            try BankQuestion.fetchAll(db, sql: "SELECT * FROM question_bank WHERE primaryNodeId = '' ORDER BY createdAt DESC LIMIT ?",
                                      arguments: [max(1, limit)])
        }) ?? []
        for question in bank {
            let match = localMatch(database: database, subject: question.subject,
                                   text: question.questionText + " " + question.chapter + " " + question.unit,
                                   knowledgePoints: question.knowledgePoints)
            guard !match.primary.isEmpty else { continue }
            proposals.append(ReclassifyProposal(
                entityKind: "bank", entityId: question.id,
                questionSummary: String(question.questionText.prefix(60)),
                subjectRaw: question.subjectRaw,
                primaryNodeId: match.primary,
                primaryNodeName: node(database: database, id: match.primary)?.name ?? match.primary,
                secondaryNodeIds: match.secondary))
        }
        return proposals
    }

    @discardableResult
    static func applyReclassify(database: AppDatabase, proposals: [ReclassifyProposal]) -> Int {
        let validIds = Set(allNodes(database: database).map { $0.id })
        let applicable = proposals.filter { validIds.contains($0.primaryNodeId) }
        guard !applicable.isEmpty else { return 0 }
        // 单个写事务批量应用，避免主线程逐条开事务
        let applied = (try? database.agentWrite { db -> Int in
            var count = 0
            for proposal in applicable {
                let secondaryJSON = encodeIds(Array(proposal.secondaryNodeIds.prefix(3)))
                let table = proposal.entityKind == "mistake" ? "mistakes" : "question_bank"
                try db.execute(sql: """
                    UPDATE \(table) SET primaryNodeId = ?, secondaryNodeIdsJSON = ?,
                    classifyState = '已归类', updatedAt = ? WHERE id = ? AND primaryNodeId = ''
                    """, arguments: [proposal.primaryNodeId, secondaryJSON, Date(), proposal.entityId])
                if db.changesCount > 0 { count += 1 }
            }
            return count
        }) ?? 0
        if applied > 0 { database.bumpDataVersion() }
        return applied
    }

    static func encodeIds(_ ids: [String]) -> String {
        guard let data = try? JSONEncoder().encode(ids),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    static func decodeIds(_ json: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }
}


// MARK: - S06/S07/S08 核心纯函数（deepseek-v4-pro 写核心，协调者修正后整合）

/// S06 分类置信度判定：置信度未标注存 0；百分数自动归一；低置信标「未确定」待用户改。
enum ClassifyCore {
    static let uncertainThreshold = 0.6

    static func state(primaryId: String, confidence: Double?) -> (state: String, confidence: Double) {
        var conf = confidence ?? 0
        if conf <= 0 { conf = 0 }
        else if conf > 1 && conf <= 100 { conf = conf / 100 }
        else if conf > 100 { conf = 1 }
        if primaryId.isEmpty { return ("待归类", conf) }
        if conf > 0 && conf < uncertainThreshold { return ("未确定", conf) }
        return ("已归类", conf)
    }

    /// S07 相似纠正检索打分：字符二元组交集（中文+字母数字）+ 字段权重。
    static func similarity(query: String, summary: String, field: String) -> Int {
        let common = bigrams(query).intersection(bigrams(summary)).count
        let weight: Int
        if field.contains("错因") || field.contains("主考点") { weight = 6 }
        else if field.contains("科目") || field.contains("知识点") || field.contains("题型") { weight = 4 }
        else if field.contains("难度") { weight = 2 }
        else { weight = 0 }
        return common * 2 + weight
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let chars = Array(text.lowercased().filter { $0.isLetter || $0.isNumber })
        guard chars.count >= 2 else { return [] }
        var result: Set<String> = []
        for i in 0..<(chars.count - 1) {
            result.insert(String(chars[i]) + String(chars[i + 1]))
        }
        return result
    }
}

/// S08 变式题独立复解答案比对：宁可误判不一致（标未验证），不可误判一致。
/// 禁止子串包含判定（旧实现 1 与 10 会误判一致）；规范化保留 - . / % 防 1.5 与 15 混淆。
enum VariantAnswerCheck {
    static func answersMatch(_ a: String, _ b: String) -> Bool {
        let lightA = normalizeLight(a)
        let lightB = normalizeLight(b)
        let normA = normalizeFull(a)
        let normB = normalizeFull(b)
        if normA.isEmpty || normB.isEmpty { return false }
        let percentA = lightA.contains("%") || lightA.contains("％")
        let percentB = lightB.contains("%") || lightB.contains("％")
        if percentA != percentB { return false }
        if normA == normB { return true }
        if let da = parseNumeric(lightA, allowPercent: percentA),
           let db = parseNumeric(lightB, allowPercent: percentB) {
            return abs(da - db) <= 1e-9
        }
        if let setA = letterSet(normA), let setB = letterSet(normB) {
            return setA == setB
        }
        return false
    }

    /// 题干规范化：判断变式题与原题是否只是格式不同、内容完全相同。
    static func normalizedQuestion(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func normalizeLight(_ s: String) -> String {
        var t = String(s.lowercased().filter { !$0.isWhitespace })
        t = t.replacingOccurrences(of: "\\", with: "")
        t = t.replacingOccurrences(of: "$", with: "")
        let prefixes = ["答案是", "答案：", "答案:", "答案", "x=", "y=", "x＝", "y＝"]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes where t.hasPrefix(prefix) {
                t = String(t.dropFirst(prefix.count))
                changed = true
            }
        }
        return t
    }

    private static func normalizeFull(_ s: String) -> String {
        // 保留负号/小数点/分数线/百分号，避免 1.5=15、-2=2、1/2=12 误判
        String(normalizeLight(s).filter {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "/" || $0 == "%" || $0 == "％"
        })
    }

    private static func parseNumeric(_ s: String, allowPercent: Bool) -> Double? {
        var cleaned = ""
        for ch in s {
            if ch == "%" || ch == "％" {
                if allowPercent { continue }
                return nil
            }
            if ch.isNumber || ch == "." || ch == "/" || ch == "-" || ch == "+" {
                cleaned.append(ch)
            } else if ch.isPunctuation || ch.isSymbol {
                continue
            } else {
                return nil
            }
        }
        if cleaned.isEmpty { return nil }
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count > 2 { return nil }
        if parts.count == 2 {
            guard let numerator = Double(String(parts[0])),
                  let denominator = Double(String(parts[1])), denominator != 0 else { return nil }
            return numerator / denominator
        }
        return Double(cleaned)
    }

    private static func letterSet(_ s: String) -> Set<Character>? {
        guard s.count >= 1, s.count <= 4 else { return nil }
        var set: Set<Character> = []
        for ch in s {
            guard ch == "a" || ch == "b" || ch == "c" || ch == "d" else { return nil }
            set.insert(ch)
        }
        // AAB 与 AB 不视为同一组选项
        return set.count == s.count ? set : nil
    }
}

// MARK: - 四阶段提示词（识别 → 分类 → 解析 → 校验）

enum FourStagePrompt {
    static let recognition = """
    【阶段1·识别】忠实还原原题，不得补写缺失条件；无法辨认处标 unknown（或【此处看不清】），绝不猜测补全；\
    严格区分印刷题干、学生笔迹、教师批注，笔迹与批注单独标注，不混入题干。
    """

    static func classification(candidatesText: String, correctionsText: String) -> String {
        var text = """
        【阶段2·分类】主考点与次考点只能从下面候选 ID 中选择（以解题必需的核心知识为主考点，不以题面关键词乱挂）；\
        次考点最多 3 个；候选里没有合适的，primaryNodeId 填 "unmatched"、secondaryNodeIds 填 []，绝不自创 ID 或新节点。
        候选考点（ID + 路径）：
        \(candidatesText)
        """
        if !correctionsText.isEmpty {
            text += "\n" + correctionsText
        }
        return text
    }

    static let explanation = """
    【阶段3·解析】只用高一已学知识解答（不用大学方法）；写明关键依据、易错步骤与适用条件，单独给出易错点提示；\
    条件不足时停止推导并说明缺什么条件，不得编造答案。
    """

    static let validation = """
    【阶段4·校验】输出前自检：答案代回原题复核一遍；科目/错因/题型只能填给定枚举值；\
    primaryNodeId/secondaryNodeIds 必须逐字来自候选 ID 列表；字段缺失填 null 或空字符串，只输出 JSON。
    """

    static let errorReasonRule = """
    错因规则：区分观察事实与推测。没有学生作答过程或口述时不得武断断言错因——\
    此时 errorReason 填 "其他"、needAskErrorReason 填 true，并在 askQuestion 里提一个针对性问题（如当时卡在哪一步）。
    """
}

// MARK: - 记录字段便捷访问

extension Mistake {
    var secondaryNodeIds: [String] {
        get { KnowledgeTree.decodeIds(secondaryNodeIdsJSON) }
        set { secondaryNodeIdsJSON = KnowledgeTree.encodeIds(Array(newValue.prefix(3))) }
    }
    var verifyStatusEnum: VerifyStatus {
        get { VerifyStatus(rawValue: verifyStatus) ?? .confirmed }
        set { verifyStatus = newValue.rawValue }
    }
}

extension BankQuestion {
    var secondaryNodeIds: [String] {
        get { KnowledgeTree.decodeIds(secondaryNodeIdsJSON) }
        set { secondaryNodeIdsJSON = KnowledgeTree.encodeIds(Array(newValue.prefix(3))) }
    }
    var verifyStatusEnum: VerifyStatus {
        get { VerifyStatus(rawValue: verifyStatus) ?? .pending }
        set { verifyStatus = newValue.rawValue }
    }
}

extension KnowledgeBaseEntry {
    var verifyStatusEnum: VerifyStatus {
        get { VerifyStatus(rawValue: verifyStatus) ?? .pending }
        set { verifyStatus = newValue.rawValue }
    }
}

extension Material {
    var mappedNodeIds: [String] {
        get { KnowledgeTree.decodeIds(mappedNodeIdsJSON) }
        set { mappedNodeIdsJSON = KnowledgeTree.encodeIds(newValue) }
    }
}
