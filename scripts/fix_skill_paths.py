#!/usr/bin/env python3
"""修复技能 SKILL.md 文件中的硬编码旧路径

用法:
  python fix_skill_paths.py

运行前请:
1. 修改 OLD_USER 和 NEW_USER 的值
2. 修改 FILES 列表，添加需要修复的技能文件路径
"""
import re

# ============================================================
# 配置 - 使用前请修改!
# ============================================================
OLD_USER = "旧用户名"    # 如 "Kinter"
NEW_USER = "新用户名"    # 如 "sika"

# 需要修复的技能文件列表
# 使用 grep -rl "旧用户名" ~/.workbuddy/skills/ 找到所有含旧路径的文件
FILES = [
    # 示例: r"C:\Users\新用户名\.workbuddy\skills\某个技能\SKILL.md",
]
# ============================================================

for fp in FILES:
    try:
        with open(fp, 'r', encoding='utf-8') as f:
            content = f.read()

        original = content

        # 替换所有路径格式
        content = content.replace(f'C:\\Users\\{OLD_USER}\\', f'C:\\Users\\{NEW_USER}\\')
        content = content.replace(f'C:/Users/{OLD_USER}/', f'C:/Users/{NEW_USER}/')
        content = content.replace(f'c:\\Users\\{OLD_USER}\\', f'C:\\Users\\{NEW_USER}\\')
        content = content.replace(f'c:/Users/{OLD_USER}/', f'C:/Users/{NEW_USER}/')

        if content != original:
            with open(fp, 'w', encoding='utf-8', newline='') as f:
                f.write(content)
            print(f'UPDATED: {fp}')
        else:
            print(f'SKIP (no changes): {fp}')
    except Exception as e:
        print(f'ERROR: {fp}: {e}')
