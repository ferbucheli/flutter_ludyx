local UI = require("components");

local value = 0
local title = "Loading…"
local detail = ""
local started = false

local function loadTodo()
  if started then
    return
  end
  started = true
  Http.get("https://jsonplaceholder.typicode.com/todos/1", function(res)
    if res.status == 200 and res.json ~= nil then
      title = tostring(res.json.title)
      if res.json.completed then
        detail = "Done"
      else
        detail = "Open"
      end
    else
      title = "Unavailable"
      detail = ""
    end
    Flutter.rebuild()
  end)
end

local function HomeView()
  loadTodo()
  return UI.MultiWidget({
    direction = "vertical",
    crossAlignment = "center",
    alignment = "center",
    spacing = 16,
    children = {
      UI.TextWidget({
        value = "Home Screen",
        style = {
          fontSize = 24,
          fontWeight = 600
        }
      }),
      UI.ClickableWidget({
        onClick = function()
          Navigator.pushNamed("/detail")
        end,
        child = UI.TextWidget({
          value = "Open Detail"
        }),
      }),
      UI.TextWidget({
        value = title,
      }),
      UI.TextWidget({
        value = detail,
      }),
      UI.TextWidget({
        value = "set the counter below",
      }),
      UI.TextWidget({
        value = tostring(value),
        style = {
          fontSize = 28,
          fontWeight = 800
        }
      }),
      UI.ClickableWidget({
        onClick = function()
          value = value + 1
          Flutter.rebuild();
        end,
        child = UI.TextWidget({
          value = "increase"
        }),
      })
    }
  })
end

return HomeView
