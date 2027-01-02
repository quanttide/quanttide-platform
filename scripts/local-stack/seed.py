#!/usr/bin/env python3
"""本地完整栈幂等种子：admin 登录 → 学年/课程/课时 → 班级/作业 → seed.json。
全部走本地网关 http://localhost:8080，只用 Python 3 标准库。"""

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

GATEWAY = "http://localhost:8080"
ADMIN_USER = "admin"
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "admin-local-123456")
STACK_DIR = os.path.join(os.path.expanduser("~"), ".quanttide", "local-stack")
SEED_FILE = os.path.join(STACK_DIR, "seed.json")

COURSE_NAME = "local-demo"
COURSE_TITLE = "本地演练课"
LEVEL_KEY = "大一"
LESSON_TITLE = "本地演练课时1"
LESSON_LITE_ID = "local-demo-lesson1"
CLASS_ID = "local-demo-class"
CLASS_NAME = "本地演练班"
ASSIGNMENT_TITLE = "本地演练作业1"


def request(method, path, body=None, token=None, form=None, expect=(200, 201, 204)):
    url = GATEWAY + path
    headers = {}
    data = None
    if form is not None:
        data = urllib.parse.urlencode(form).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    elif body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            status = resp.status
    except urllib.error.HTTPError as e:
        raw = e.read()
        status = e.code
    except Exception as e:
        raise SystemExit("请求失败 %s %s: %r" % (method, path, e))
    parsed = None
    if raw:
        try:
            parsed = json.loads(raw.decode())
        except Exception:
            parsed = raw.decode(errors="replace")
    if status not in expect:
        raise SystemExit(
            "HTTP %s 不符合预期 %s %s %s: %s"
            % (status, method, path, expect, raw.decode(errors="replace"))
        )
    return status, parsed


def main():
    print("== 1. admin 登录 ==")
    status, token_resp = request(
        "POST",
        "/qtcloud-auth/oauth/token",
        form={
            "grant_type": "password",
            "username": ADMIN_USER,
            "password": ADMIN_PASSWORD,
        },
    )
    token = token_resp.get("access_token", "")
    if not token:
        raise SystemExit("admin 登录未返回 access_token: %s" % token_resp)
    status, me = request("GET", "/qtcloud-auth/userinfo", token=token)
    role = me.get("role") if isinstance(me, dict) else None
    print("admin 登录成功 (token 端点 %s, userinfo %s, role=%s, username=%s)" % (status, status, role, me.get("username")))

    print("== 2. 课程云 ==")
    status, levels = request("GET", "/qtcloud-course/levels")
    level_key = None
    if isinstance(levels, list):
        enabled = [lv for lv in levels if lv.get("enabled", True) is not False]
        for lv in enabled:
            if lv.get("key") == LEVEL_KEY:
                level_key = lv.get("key")
                break
        if level_key is None and enabled:
            level_key = enabled[0].get("key")
    if level_key is None:
        status, created_level = request(
            "POST", "/qtcloud-course/levels", body={"key": LEVEL_KEY}, token=token
        )
        level_key = created_level.get("key", LEVEL_KEY)
        print("新建学年 %s (HTTP %s)" % (level_key, status))
    else:
        print("学年字典已有可用项: %s" % level_key)

    status, courses = request("GET", "/qtcloud-course/courses")
    course = None
    if isinstance(courses, list):
        for c in courses:
            if c.get("name") == COURSE_NAME:
                course = c
                break
    if course is None:
        status, course = request(
            "POST",
            "/qtcloud-course/courses",
            body={
                "name": COURSE_NAME,
                "title": COURSE_TITLE,
                "level": level_key,
                "online": True,
            },
            token=token,
        )
        print("新建课程 %s (HTTP %s)" % (course.get("id"), status))
    else:
        print("课程已存在，复用 %s" % course.get("id"))
    course_id = course["id"]

    status, lessons = request("GET", "/qtcloud-course/courses/%s/lessons" % course_id)
    lesson = None
    if isinstance(lessons, list):
        for l in lessons:
            if l.get("liteId") == LESSON_LITE_ID:
                lesson = l
                break
    if lesson is None:
        status, lesson = request(
            "POST",
            "/qtcloud-course/courses/%s/lessons" % course_id,
            body={
                "title": LESSON_TITLE,
                "content": "本地演练课时内容",
                "status": "published",
                "liteId": LESSON_LITE_ID,
                "duration": "10min",
            },
            token=token,
        )
        print("新建课时 %s (HTTP %s)" % (lesson.get("id"), status))
    else:
        print("课时已存在，复用 %s" % lesson.get("id"))
    lesson_id = lesson["id"]

    print("== 3. 学习云 ==")
    status, classes = request("GET", "/qtcloud-learn/classes")
    klass = None
    if isinstance(classes, list):
        for c in classes:
            if c.get("id") == CLASS_ID or c.get("name") == CLASS_NAME:
                klass = c
                break
    if klass is None:
        status, klass = request(
            "POST",
            "/qtcloud-learn/classes",
            body={"id": CLASS_ID, "name": CLASS_NAME, "status": "recruiting"},
            token=token,
        )
        print("新建班级 %s (HTTP %s)" % (klass.get("id"), status))
    else:
        print("班级已存在，复用 %s" % klass.get("id"))
    class_id = klass["id"]

    status, assignments = request("GET", "/qtcloud-learn/classes/%s/assignments" % class_id, token=token)
    assignment = None
    if isinstance(assignments, list):
        for a in assignments:
            if a.get("title") == ASSIGNMENT_TITLE:
                assignment = a
                break
    if assignment is None:
        status, assignment = request(
            "POST",
            "/qtcloud-learn/classes/%s/assignments" % class_id,
            body={
                "title": ASSIGNMENT_TITLE,
                "type": "练习",
                "brief": "本地演练作业：提交一个作品链接",
                "status": "published",
            },
            token=token,
        )
        print("新建作业 %s (HTTP %s)" % (assignment.get("id"), status))
    else:
        print("作业已存在，复用 %s" % assignment.get("id"))
    assignment_id = assignment["id"]

    seed = {
        "admin": {"username": ADMIN_USER, "password": ADMIN_PASSWORD, "role": role},
        "gateway": GATEWAY,
        "course": {"id": course_id, "name": course.get("name"), "title": course.get("title"), "level": level_key},
        "lesson": {"id": lesson_id, "liteId": LESSON_LITE_ID, "title": lesson.get("title")},
        "class": {"id": class_id, "name": klass.get("name"), "status": klass.get("status")},
        "assignment": {"id": assignment_id, "title": assignment.get("title"), "class_id": class_id},
    }
    os.makedirs(STACK_DIR, exist_ok=True)
    with open(SEED_FILE, "w", encoding="utf-8") as f:
        json.dump(seed, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print("== 4. 种子结果 ==")
    print("课程 id/name: %s / %s" % (course_id, course.get("name")))
    print("课时 id: %s (liteId=%s)" % (lesson_id, LESSON_LITE_ID))
    print("班级 id: %s (%s)" % (class_id, klass.get("name")))
    print("作业 id: %s (%s)" % (assignment_id, assignment.get("title")))
    print("admin 账号: %s / %s" % (ADMIN_USER, ADMIN_PASSWORD))
    print("已写入: %s" % SEED_FILE)


if __name__ == "__main__":
    main()
