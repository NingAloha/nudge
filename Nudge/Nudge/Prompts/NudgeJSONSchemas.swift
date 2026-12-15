import Foundation

/// OpenAI Structured Outputs (strict: true) 与 json_object 降级模式 Schema 定义
nonisolated enum NudgeJSONSchemas {
  static let turnResponseSchemaName = "nudge_turn_response"

  static func strictResponseFormatDictionary() -> [String: Any] {
    [
      "type": "json_schema",
      "json_schema": [
        "name": turnResponseSchemaName,
        "strict": true,
        "schema": [
          "type": "object",
          "additionalProperties": false,
          "required": [
            "assistant_reply",
            "created_items",
            "item_updates",
            "suggest_mirror_glance",
          ],
          "properties": [
            "assistant_reply": [
              "type": "string",
              "description": "给用户的自然、克制、像真人朋友一样的简短回复（1~3句），禁止系统播报腔或清单编号。",
            ],
            "created_items": [
              "type": "array",
              "description": "从用户本句话中新拆解出的结构化记录列表；若纯闲聊或仅询问进度则为空数组。",
              "items": [
                "type": "object",
                "additionalProperties": false,
                "required": [
                  "kind",
                  "content",
                  "raw_excerpt",
                  "target_time_iso",
                  "reminder_time_iso",
                  "nudge_prompt",
                ],
                "properties": [
                  "kind": [
                    "type": "string",
                    "enum": [
                      "completedLog",
                      "scheduledAction",
                      "openAction",
                      "thought",
                    ],
                  ],
                  "content": [
                    "type": "string",
                    "description": "提炼后的简短动宾或陈述短语（尽量 4~24 字）。",
                  ],
                  "raw_excerpt": [
                    "type": ["string", "null"]
                  ],
                  "target_time_iso": [
                    "type": ["string", "null"],
                    "description": "带时区偏移的 ISO-8601 字符串，仅 scheduledAction 填写，其余为 null。",
                  ],
                  "reminder_time_iso": [
                    "type": ["string", "null"],
                    "description": "建议触发本地通知的时间（ISO-8601 含时区），不需要提醒时为 null。",
                  ],
                  "nudge_prompt": [
                    "type": ["string", "null"],
                    "description": "当 reminder_time_iso 非空时必填：真人朋友口吻提醒文案。",
                  ],
                ],
              ],
            ],
            "item_updates": [
              "type": "array",
              "description": "对上下文中已有条目的状态或时间修改。",
              "items": [
                "type": "object",
                "additionalProperties": false,
                "required": [
                  "item_id",
                  "action",
                  "updated_content",
                  "new_target_time_iso",
                  "new_reminder_time_iso",
                  "new_nudge_prompt",
                ],
                "properties": [
                  "item_id": [
                    "type": "string",
                    "description": "必须精确匹配上下文提供的已有条目 UUID。",
                  ],
                  "action": [
                    "type": "string",
                    "enum": [
                      "complete",
                      "reschedule",
                      "defer",
                      "dismiss",
                      "update_content",
                    ],
                  ],
                  "updated_content": [
                    "type": ["string", "null"]
                  ],
                  "new_target_time_iso": [
                    "type": ["string", "null"]
                  ],
                  "new_reminder_time_iso": [
                    "type": ["string", "null"]
                  ],
                  "new_nudge_prompt": [
                    "type": ["string", "null"]
                  ],
                ],
              ],
            ],
            "suggest_mirror_glance": [
              "type": "boolean"
            ],
          ],
        ],
      ],
    ]
  }

  static func jsonObjectResponseFormatDictionary() -> [String: Any] {
    ["type": "json_object"]
  }

  static func fallbackSchemaInstruction() -> String {
    """
    ## json 输出格式约束（严格遵守，仅输出合法的 json 对象，勿使用 Markdown 代码块）
    {
      "assistant_reply": "string (真人朋友口吻简短回复)",
      "created_items": [
        {
          "kind": "completedLog | scheduledAction | openAction | thought",
          "content": "string",
          "raw_excerpt": "string | null",
          "target_time_iso": "ISO-8601 string with offset | null",
          "reminder_time_iso": "ISO-8601 string with offset | null",
          "nudge_prompt": "string | null"
        }
      ],
      "item_updates": [
        {
          "item_id": "上下文中已有的 UUID 字符串",
          "action": "complete | reschedule | defer | dismiss | update_content",
          "updated_content": "string | null",
          "new_target_time_iso": "ISO-8601 string with offset | null",
          "new_reminder_time_iso": "ISO-8601 string with offset | null",
          "new_nudge_prompt": "string | null"
        }
      ],
      "suggest_mirror_glance": false
    }
    """
  }
}
