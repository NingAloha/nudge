import Foundation

/// 最小正交的 5 个 OpenAI Function Calling 工具定义，彻底避免模型手算 ISO-8601 时间或遗漏状态变更
nonisolated enum NudgeToolDefinitions {
  static func allTools() -> [[String: Any]] {
    [
      logFootprintTool(),
      createItemTool(),
      rescheduleItemTool(),
      completeItemTool(),
      dismissItemTool(),
    ]
  }

  private static func logFootprintTool() -> [String: Any] {
    [
      "type": "function",
      "function": [
        "name": "log_footprint",
        "description": "仅记录此前不在待办列表中的已完成事项（足迹），例如“刚把脚本跑通了”。若完成的是已有待办，请只调用 complete_item，严禁重复调用本工具。",
        "parameters": [
          "type": "object",
          "properties": [
            "title": [
              "type": "string",
              "description": "简短清晰的已完成事项描述（4~24字），例如“把脚本跑通了”。",
            ]
          ],
          "required": ["title"],
        ],
      ],
    ]
  }

  private static func createItemTool() -> [String: Any] {
    [
      "type": "function",
      "function": [
        "name": "create_item",
        "description": "创建一条新的待办/提醒（action）或随想念头（thought）。若带有具体时间或提醒要求，必须传入结构化 time_spec。",
        "parameters": [
          "type": "object",
          "properties": [
            "title": [
              "type": "string",
              "description": "简短清晰的事项内容（4~24字），例如“把实验报告发给学长”或“晚上想去吹吹风”。",
            ],
            "kind": [
              "type": "string",
              "enum": ["action", "thought"],
              "description": "action=需要去做的待办或定时提醒；thought=随想、感受或非强迫性念头。",
            ],
            "time_spec": timeSpecSchema(
              description: "可选时间规格。仅当需要定时提醒或有时间锚点时填写；无时间普通待办或随想不传。"
            ),
            "is_deadline": [
              "type": "boolean",
              "description": "若用户表达“X点前完成/截止”设为 true（系统会自动提前约20分钟提醒）；若为“X点提醒我/做某事”设为 false。",
            ],
            "nudge_prompt": [
              "type": "string",
              "description":
                "当有 time_spec 时建议提供：真人朋友口吻的提醒文案，如“快三点了，实验报告发给学长了没？”。禁止“提醒：”“即将逾期”等机械词。",
            ],
          ],
          "required": ["title", "kind"],
        ],
      ],
    ]
  }

  private static func rescheduleItemTool() -> [String: Any] {
    [
      "type": "function",
      "function": [
        "name": "reschedule_item",
        "description": "修改已有事项的时间或延后提醒；若命中的是今天刚划掉（dismissed）的条目，会自动将其重新激活并设置新提醒。",
        "parameters": [
          "type": "object",
          "properties": [
            "target": [
              "type": "string",
              "description":
                "目标条目的 item_id（优先）或标题关键词。仅当指向唯一确定条目时传入；若用户模糊指代在当前列表中匹配到 2 个及以上候选（如“喝东西那个”对应“喝温水”和“喝咖啡”），严禁替用户猜测二选一，请先向用户反问或原样传入模糊词触发内核歧义确认。",
            ],
            "time_spec": timeSpecSchema(
              description: "新的时间规格（必填）。相对时长用 relative，具体钟点用 calendar。"
            ),
            "is_deadline": [
              "type": "boolean",
              "description": "是否为截止时间（X点前）。",
            ],
            "nudge_prompt": [
              "type": "string",
              "description": "新的真人朋友口吻提醒文案，语气温和自然。",
            ],
          ],
          "required": ["target", "time_spec"],
        ],
      ],
    ]
  }

  private static func completeItemTool() -> [String: Any] {
    [
      "type": "function",
      "function": [
        "name": "complete_item",
        "description": "将某条活跃待办标为已完成（并自动取消其未触发的通知）。",
        "parameters": [
          "type": "object",
          "properties": [
            "target": [
              "type": "string",
              "description": "目标条目的 item_id（优先）或标题关键词。",
            ]
          ],
          "required": ["target"],
        ],
      ],
    ]
  }

  private static func dismissItemTool() -> [String: Any] {
    [
      "type": "function",
      "function": [
        "name": "dismiss_item",
        "description": "将某条事项划掉（用户明确表示不做了、取消了），并自动撤销其通知。",
        "parameters": [
          "type": "object",
          "properties": [
            "target": [
              "type": "string",
              "description": "目标条目的 item_id（优先）或标题关键词。",
            ]
          ],
          "required": ["target"],
        ],
      ],
    ]
  }

  private static func timeSpecSchema(description: String) -> [String: Any] {
    [
      "type": "object",
      "description": description,
      "properties": [
        "mode": [
          "type": "string",
          "enum": ["relative", "calendar", "shift"],
          "description":
            "relative=从现在起延迟（如30秒后、半小时后叫我）；shift=基于该条目原定时间做相对加减（如往后推15分钟、提前半小时）；calendar=具体日历钟点（如今天15:00、明晚20:00）。",
        ],
        "hours": [
          "type": "integer",
          "description": "mode=relative 时的小时数。",
        ],
        "minutes": [
          "type": "integer",
          "description": "mode=relative 时的分钟数。",
        ],
        "seconds": [
          "type": "integer",
          "description": "mode=relative 时的秒数（如“30秒后”传 seconds: 30）。",
        ],
        "delta_hours": [
          "type": "integer",
          "description": "mode=shift 时基于原定时间增减的小时数（正数延后，负数提前）。",
        ],
        "delta_minutes": [
          "type": "integer",
          "description": "mode=shift 时基于原定时间增减的分钟数（如往后推15分钟传 15，提前半小时传 -30）。",
        ],
        "day_offset": [
          "type": "integer",
          "description": "mode=calendar 时相对于今天的天数偏移：0=今天，1=明天，2=后天。",
        ],
        "hour": [
          "type": "integer",
          "description": "mode=calendar 时的 24 小时制小时（0~23）。",
        ],
        "minute": [
          "type": "integer",
          "description": "mode=calendar 时的分钟（0~59），整点传 0。",
        ],
      ],
      "required": ["mode"],
    ]
  }
}
