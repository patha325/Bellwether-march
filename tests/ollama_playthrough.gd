extends SceneTree

var game
var received: Dictionary
var request_error := ""
var request_finished := false

func _initialize() -> void:
  call_deferred("_run")

func _run() -> void:
  var args := OS.get_cmdline_user_args()
  if args.size() != 1 or args[0].strip_edges().is_empty():
    _finish(2, "Usage: godot --headless --path . --script res://tests/ollama_playthrough.gd -- MODEL_TAG")
    return

  var scene := load("res://main.tscn") as PackedScene
  if scene == null:
    _finish(1, "Could not load the main game scene.")
    return
  game = scene.instantiate()
  root.add_child(game)
  game.ollama.base_url = "http://127.0.0.1:11434"
  game.ollama.response_received.connect(_on_response)
  game.ollama.request_failed.connect(_on_failure)
  game.model_input.text = args[0]
  # Use a Wizard and Rogue for predictable ranged combat, with normal game rules.
  game.class_selectors[0].select(3)
  game.class_selectors[0].item_selected.emit(3)

  if not await _intent(
    "I try to persuade Warden Edda to unlock the gate so we can investigate the bell.",
    ["persuade"]
  ):
    return
  if not game.story_flags.gate_open or game.story_flags.guard_trust != 1:
    _finish(1, "The persuaded warden did not grant trust and unlock the gate.")
    return

  if not await _intent(
    "I examine the dirt outside the ossuary and investigate whether anyone left tracks.",
    ["investigate", "perception", "survival"]
  ):
    return
  if not game.story_flags.clue_found:
    _finish(1, "The investigation did not record the clue.")
    return

  # Fixture dice only: gameplay and encounter transitions use the ordinary handlers.
  game.test_roll_queue.append_array([20, 17, 15, 2, 1])
  game.story_button.pressed.emit()
  if game.story_phase != "combat":
    _finish(1, "The story button did not start combat.")
    return
  for index in range(game.enemies.size()):
    var current: Dictionary = game._active_party_actor()
    if current.get("class_name", "") != ["Wizard", "Rogue"][index]:
      _finish(1, "Unexpected initiative order.")
      return
    game.selected_pos = game.enemies[index].pos
    game.test_roll_queue.append_array([20, 10 if index == 0 else 6, 10 if index == 0 else 6])
    game.attack_button.pressed.emit()
    if game.enemies[index].hp != 0:
      _finish(1, "The expected tactical attack did not defeat its target.")
      return
    game.test_roll_queue.clear()
    if index == 0:
      game.end_turn_button.pressed.emit()
  if game.story_phase != "abbey":
    _finish(1, "Combat did not advance to the abbey.")
    return
  game.story_button.pressed.emit()
  if game.story_phase != "complete" or game.story_ending != "sexton_exposed_with_guard":
    _finish(1, "Expected the joint investigation ending; got %s." % game.story_ending)
    return
  _finish(0, "PASS: two structured endpoint responses, gate, clue, tactical combat, and joint investigation ending.")

func _intent(prompt: String, allowed_actions: Array) -> bool:
  received = {}
  request_error = ""
  request_finished = false
  game.test_roll_queue.assign([20])
  game.intent_input.text = prompt
  game.intent_input.text_submitted.emit(prompt)
  var deadline := Time.get_ticks_msec() + 95000
  while not request_finished and Time.get_ticks_msec() < deadline:
    await create_timer(0.05).timeout
  game.test_roll_queue.clear()

  if not request_finished or not request_error.is_empty():
    _finish(1, "Ollama response required; local fallback is not a pass. %s" % (
      request_error if request_finished else "Timed out waiting for the endpoint."
    ))
    return false

  var schema: Dictionary = game.ollama.OUTPUT_SCHEMA
  for key in schema.required:
    var rule: Dictionary = schema.properties[key]
    var value: Variant = received.get(key)
    if rule.type == "integer":
      if not (value is int or value is float) or float(value) != floorf(float(value)) or float(value) < rule.minimum or float(value) > rule.maximum:
        _finish(1, "Endpoint returned an invalid %s (expected an integer from 5 to 25)." % key)
        return false
    elif not value is String or value.strip_edges().is_empty() or (rule.has("enum") and value not in rule["enum"]):
      _finish(1, "Endpoint returned a missing or invalid %s." % key)
      return false
  if received.action not in allowed_actions:
    _finish(1, "Unexpected action: %s; expected one of %s." % [received.action, allowed_actions])
    return false
  print("PASS: structured %s check (DC %s)" % [received.action, received.dc])
  return true

func _on_response(payload: Dictionary) -> void:
  received = payload
  request_finished = true

func _on_failure(reason: String) -> void:
  request_error = reason
  request_finished = true

func _finish(code: int, message: String) -> void:
  if code == 0:
    print(message)
  else:
    printerr(message)
  if is_instance_valid(game):
    game.queue_free()
  await process_frame
  quit(code)
