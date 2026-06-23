#!/usr/bin/env python3
"""
WorkBuddy 备份迁移 -- 项目迁移 + 路径替换

核心功能:
1. 将备份中的项目对话目录复制到当前 ~/.workbuddy/projects/
2. 自动将目录名中的旧用户名替换为新用户名
3. 替换 JSONL/JSON/MD 文件内的所有路径引用

用法:
  python migrate_projects.py --dry-run   # 预览
  python migrate_projects.py             # 执行

运行前请修改下方的配置块。
"""

import os
import sys
import json
import shutil
import argparse
from pathlib import Path
from datetime import datetime

# ============================================================
# 配置 - 使用前请修改!
# ============================================================
BACKUP_ROOT = Path(r"备份文件夹路径")     # 如: Path(r"C:\Users\xxx\Desktop\WorkBuddy_Backup_20260623-104237")
DOT_WORKBUDDY_BACKUP = BACKUP_ROOT / "DotWorkBuddy"
TARGET_DOT = Path.home() / ".workbuddy"

OLD_USER = "旧用户名"       # 如 "Kinter"
NEW_USER = "新用户名"       # 如 "sika"
OLD_HOSTNAME = "旧主机名"   # 如 "DESKTOP-MD3QCKH"
NEW_HOSTNAME = "新主机名"   # 如 "DESKTOP-OTFTJBR"

# 需要创建的目标工作区目录
WORKSPACE_DIRS = [
    # 示例: r"C:\Users\新用户名\Desktop\项目名",
    # 示例: r"C:\Users\新用户名\Documents\project",
]

# 需要处理文本替换的文件扩展名
TEXT_EXTS = {'.json', '.jsonl', '.md', '.txt', '.log', '.yaml', '.yml', '.toml', '.cfg', '.ini', '.csv'}
# ============================================================

# 路径替换映射 (自动生成)
PATH_MAPPINGS = [
    (f"C:\\\\Users\\\\{OLD_USER}\\\\", f"C:\\\\Users\\\\{NEW_USER}\\\\"),
    (f"c:\\\\Users\\\\{OLD_USER}\\\\", f"C:\\\\Users\\\\{NEW_USER}\\\\"),
    (f"C:\\Users\\{OLD_USER}\\\\", f"C:\\Users\\{NEW_USER}\\\\"),
    (f"c:\\Users\\{OLD_USER}\\\\", f"C:\\Users\\{NEW_USER}\\\\"),
    (f"C:/Users/{OLD_USER}/", f"C:/Users/{NEW_USER}/"),
    (f"c:/Users/{OLD_USER}/", f"C:/Users/{NEW_USER}/"),
    (OLD_HOSTNAME, NEW_HOSTNAME),
]

def replace_paths_in_text(text):
    result = text
    for old, new in PATH_MAPPINGS:
        result = result.replace(old, new)
    return result

def should_process_text_file(filepath):
    return filepath.suffix.lower() in TEXT_EXTS

def process_text_file(filepath):
    try:
        with open(filepath, 'r', encoding='utf-8', errors='replace') as f:
            content = f.read()
    except:
        return 0
    new_content = replace_paths_in_text(content)
    if new_content != content:
        with open(filepath, 'w', encoding='utf-8', newline='') as f:
            f.write(new_content)
        return 1
    return 0

def migrate_projects(dry_run=False):
    backup_projects = DOT_WORKBUDDY_BACKUP / "projects"
    target_projects = TARGET_DOT / "projects"

    if not backup_projects.exists():
        print("[SKIP] 备份中没有 projects/ 目录")
        return

    total_dirs = 0
    total_files = 0
    total_size = 0
    replaced_count = 0

    for proj_dir in backup_projects.iterdir():
        if not proj_dir.is_dir():
            continue

        old_name = proj_dir.name
        # 目录名替换 (处理大小写变体)
        new_name = old_name.replace(OLD_USER.lower(), NEW_USER.lower())
        new_name = new_name.replace(OLD_USER.capitalize(), NEW_USER.capitalize())
        new_name = new_name.replace(OLD_USER.upper(), NEW_USER.upper())

        target_dir = target_projects / new_name

        if dry_run:
            print(f"  [DRY-RUN] {old_name} → {new_name}")
            total_dirs += 1
            continue

        if target_dir.exists():
            print(f"  [SKIP] 目标已存在: {new_name}")
            continue

        print(f"  [COPY] {old_name} → {new_name}")
        shutil.copytree(proj_dir, target_dir)

        sub_replaced = 0
        for filepath in target_dir.rglob('*'):
            if filepath.is_file():
                total_files += 1
                total_size += filepath.stat().st_size
                if should_process_text_file(filepath):
                    sub_replaced += process_text_file(filepath)

        if sub_replaced > 0:
            print(f"    > 替换 {sub_replaced} 处路径引用")

        total_dirs += 1
        replaced_count += sub_replaced

    print(f"\n  总计: {total_dirs} 个项目, {total_files} 个文件, {total_size/1024/1024:.1f} MB")
    print(f"  路径替换: {replaced_count} 处")

def main():
    parser = argparse.ArgumentParser(description='WorkBuddy 项目迁移')
    parser.add_argument('--dry-run', action='store_true', help='预览模式')
    args = parser.parse_args()

    dry_run = args.dry_run

    print("=" * 50)
    print(f"WorkBuddy 项目迁移")
    print(f"  旧用户: {OLD_USER}@{OLD_HOSTNAME}")
    print(f"  新用户: {NEW_USER}@{NEW_HOSTNAME}")
    if dry_run:
        print("  *** 预览模式 ***")
    print("=" * 50)

    if not dry_run:
        target_projects = TARGET_DOT / "projects"
        target_projects.mkdir(parents=True, exist_ok=True)
        for ws_dir in WORKSPACE_DIRS:
            try:
                Path(ws_dir).mkdir(parents=True, exist_ok=True)
            except:
                pass

    migrate_projects(dry_run)

    if dry_run:
        print("\n这是预览模式。确认无误后运行: python migrate_projects.py")

if __name__ == "__main__":
    main()
