"""src/colleo/lang/src/zh-Hans.txt from zh-Hant.txt: simplified characters, then the words people use in China. Mac only."""

import subprocess
from pathlib import Path

SRC = Path(__file__).resolve().parents[1] / "src/colleo/lang/src"
WORDS = """萤幕 屏幕|荧幕 屏幕|讯息 消息|核心程式 核心程序|程式 程序|滑鼠 鼠标|资料夹 文件夹|磁碟映像档 磁盘映像|磁碟 磁盘|登入资料 登录信息|资料 数据
档案 文件|连结 链接|专案 项目|伺服器 服务器|帐号 账号|隐私权与 隐私与|预设 默认|支援 支持|仪表板 仪表盘|登入项目 登录项|登入 登录|登出 退出登录|还原 撤销
游标 光标|便利贴 便签|便条 便签|动态岛 灵动岛|并行 随航|系统设定 系统设置|设定 设置|金钥 密钥|撷取 截取|「 “|」 ”|连接埠 端口|晶片 芯片|钥匙圈 钥匙串
音讯 音频|视窗 窗口|选单列 菜单栏|选单 菜单|快速键 快捷键|终端机 终端|输入监控 输入监视|辅助使用 辅助功能|私密 隐私|回覆 回复|网路 网络|签章 签名|签署 签名
子母画面 画中画|按右键 右键点击|捲 滚|卷动 滚动|往下卷 向下滚动|贴上 粘贴|剪下 剪切|列印 打印|全萤幕 全屏|全屏幕 全屏|简报 演示|影片 视频|主画面 主屏幕
方案 套餐|重新整理 刷新|英文 英语|法文 法语|德文 德语|西班牙文 西班牙语|日文 日语|韩文 韩语|俄文 俄语|阿拉伯文 阿拉伯语|印地文 印地语|葡萄牙文 葡萄牙语
更新版本 更高版本|空白键 空格键|描述档 描述文件|自订 自定义|储存 保存|影像 图像|选取 选中|回应 响应|资讯 信息|讯号 信号|记忆体 内存|打开 打开"""

if __name__ == "__main__":
    js = (
        f'ObjC.import("Foundation"); const s=$.NSMutableString.alloc.initWithString($.NSString.stringWithContentsOfFileEncodingError'
        f'("{SRC}/zh-Hant.txt",4,null)); s.applyTransformReverseRangeUpdatedRange("Hant-Hans",false,$.NSMakeRange(0,s.length),null); s.js'
    )
    text = subprocess.run(
        ["osascript", "-l", "JavaScript", "-e", js], capture_output=True, text=True, check=True
    ).stdout.rstrip("\n")
    for pair in WORDS.replace("\n", "|").split("|"):
        text = text.replace(*pair.split(" "))
    # 代理 is a proxy server on the mainland; an agent is 智能体.
    text = "代理服务器".join(part.replace("代理", "智能体") for part in text.split("代理服务器"))
    (SRC / "zh-Hans.txt").write_text(text + "\n", encoding="utf-8")
