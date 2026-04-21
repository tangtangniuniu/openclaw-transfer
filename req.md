## openclaw clone工具
将openclaw，使用pnpm安装的，需要从ubuntu复制到其他用户目录，如user1，使用不同的gateway端口和workspace路径,userN的端口为1878N， 配置路径为${user1}/.openclaw，注意要修改.openclaw/openclaw.json, 包括路径和端口
nodejs是nvm安装的，所以要让userN使用和ubuntu用于一样的环境变量
做一个迁移工具，一键拷贝到其他用户目录，使得多个用户可以使用各自的openclaw
在用户目录放一个工具，包含启动关闭重启此用户openclaw的命令

测试：
在本机sudo 创建一个user1，将ubuntu的openclaw clone过去

提交：
完成后提交代码到github公有仓库
