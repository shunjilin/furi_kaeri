import domain/board
import domain/card
import domain/lane
import domain/timer
import domain/user
import domain/values/non_empty_list
import domain/values/non_empty_string
import gleam/bool
import gleam/dict
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/float
import gleam/int
import gleam/json
import gleam/list
import gleam/option
import gleam/order
import gleam/result
import gleam/set
import gleam/string
import gleam/time/duration
import lustre
import lustre/attribute
import lustre/effect.{type Effect}
import lustre/element.{type Element}
import lustre/element/html
import lustre/event
import lustre/server_component
import web/api/board as board_api
import web/icons
import web/shared_message
import youid/uuid

const default_countdown_minutes = 5

type CardsUnderDraft =
  dict.Dict(lane.LaneId, String)

type CardsUnderEdit =
  set.Set(#(lane.LaneId, card.CardId))

pub type CardUnderDrag {
  CardUnderDrag(card_id: card.CardId)
}

pub type CardDroppedOn {
  CardDroppedOn(card_id: card.CardId)
}

fn card_view_id_string(card_view: CardView) -> String {
  let card.CardId(card_id_as_uuid) = case card_view {
    ShowCardView(id:, ..)
    | EditCardView(id:, ..)
    | ReviewCardView(id:, ..)
    | VotingCardView(id:, ..)
    | TalliedCardView(id:, ..) -> id
  }
  uuid.to_string(card_id_as_uuid)
}

pub type CardView {
  ShowCardView(
    id: card.CardId,
    lane_id: lane.LaneId,
    content: String,
    is_author: Bool,
  )
  EditCardView(id: card.CardId, lane_id: lane.LaneId, content: String)
  ReviewCardView(id: card.CardId, lane_id: lane.LaneId, content: String)
  VotingCardView(
    id: card.CardId,
    lane_id: lane.LaneId,
    content: String,
    voted: Bool,
  )
  TalliedCardView(
    id: card.CardId,
    lane_id: lane.LaneId,
    content: String,
    vote_count: Int,
  )
}

pub type LaneView {
  LaneView(
    id: lane.LaneId,
    title: String,
    cards: List(CardView),
    allow_adding: Bool,
    form_version: Int,
  )
}

pub type BoardView {
  BoardView(
    title: String,
    lanes: List(LaneView),
    viewer_nicknames: List(String),
  )
}

pub type CountdownTimer {
  ActiveCountdownTimer(timer: timer.Timer)
  InputCountdownTimer(minutes: Int)
}

pub type Alert {
  ErrorAlert(message: String)
}

type Sort {
  NoSort
  PopularFirst
}

pub opaque type Model {
  Model(
    board: board.Board,
    viewer_nicknames_dict: dict.Dict(user.UserId, String),
    cards_under_draft: CardsUnderDraft,
    cards_under_edit: CardsUnderEdit,
    card_under_drag: option.Option(CardUnderDrag),
    user: user.User,
    manager: Subject(board_api.Message),
    countdown_timer: CountdownTimer,
    alerts: List(Alert),
    form_versions: dict.Dict(lane.LaneId, Int),
    sort: Sort,
  )
}

pub opaque type Msg {
  AppReceivedSharedMsg(shared_message.SharedMsg)
  UserSetEditCard(lane_id: lane.LaneId, card_id: card.CardId)
  UserUnsetEditCard(lane_id: lane.LaneId, card_id: card.CardId)
  UserEditedCard(lane_id: lane.LaneId, card_id: card.CardId, content: String)
  UserAddedCard(lane_id: lane.LaneId, content: String)
  UserDeletedCard(card_id: card.CardId)
  UserRevealedBoardContents
  UserHidBoardContents
  UserDraggedCard(CardUnderDrag)
  UserDroppedCard(CardDroppedOn)
  UserStartedVoting
  UserStoppedVoting
  UserAddedCardVote(card_id: card.CardId)
  UserRemovedCardVote(card_id: card.CardId)
  UserRevealedVotes
  UserHidVotes
  UserSubmittedCountdownTimer(minutes: Int)
  UserChangedCountdownTimerInput(minutes: Int)
  UserStoppedCountdownTimer
  UserRemovedAlert(index: Int)
  UserSetSort(sort: Sort)
}

pub fn component(
  manager: Subject(board_api.Message),
  user: user.User,
  board: board.Board,
  viewer_nicknames_dict: dict.Dict(user.UserId, String),
  connection_id: String,
) -> lustre.App(Nil, Model, Msg) {
  lustre.application(
    fn(_) { init(manager, user, board, viewer_nicknames_dict, connection_id) },
    update,
    view,
  )
}

fn init(
  manager: Subject(board_api.Message),
  user: user.User,
  board: board.Board,
  viewer_nicknames_dict: dict.Dict(user.UserId, String),
  connection_id: String,
) -> #(Model, Effect(Msg)) {
  let self = process.new_subject()
  process.send(manager, board_api.GetBoardSnapshot(reply_to: self))

  let #(board, countdown_timer) = case process.receive(self, 1000) {
    Ok(snapshot) -> #(
      snapshot.board,
      get_countdown_timer_from_snapshot(snapshot),
    )
    Error(_) -> #(board, InputCountdownTimer(default_countdown_minutes))
  }

  let model =
    Model(
      board:,
      viewer_nicknames_dict:,
      countdown_timer:,
      cards_under_draft: dict.new(),
      cards_under_edit: set.new(),
      user: user,
      manager: manager,
      card_under_drag: option.None,
      alerts: [],
      form_versions: dict.new(),
      sort: NoSort,
    )

  let pubsub_effect = {
    use _, subject <- server_component.select
    process.send(
      manager,
      board_api.Subscribe(
        connection_id,
        board_api.Subscriber(client: subject, user_id: user.id(user)),
      ),
    )

    process.new_selector()
    |> process.select_map(subject, AppReceivedSharedMsg)
  }

  #(model, pubsub_effect)
}

fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    UserSetEditCard(lane_id, card_id) -> {
      let cards_under_edit =
        set.insert(model.cards_under_edit, #(lane_id, card_id))
      #(Model(..model, cards_under_edit:), effect.none())
    }

    UserUnsetEditCard(lane_id, card_id) -> {
      let cards_under_edit =
        set.delete(model.cards_under_edit, #(lane_id, card_id))
      #(Model(..model, cards_under_edit:), effect.none())
    }

    UserAddedCard(lane_id, content) -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(
            model.manager,
            board_api.AddCard(user_id: user.id(model.user), lane_id:, content:),
          )
        })
      let cards_under_draft = dict.insert(model.cards_under_draft, lane_id, "")
      // Increment the version counter for this lane to force a fresh input
      // render, and empty the input.
      let current_version =
        dict.get(model.form_versions, lane_id) |> result.unwrap(0)
      let form_versions =
        dict.insert(model.form_versions, lane_id, current_version + 1)
      #(Model(..model, cards_under_draft:, form_versions:), run_cmd)
    }

    UserEditedCard(lane_id, card_id, content) -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(
            model.manager,
            board_api.EditCard(user_id: user.id(model.user), card_id:, content:),
          )
        })
      let cards_under_edit =
        set.delete(model.cards_under_edit, #(lane_id, card_id))
      #(Model(..model, cards_under_edit:), run_cmd)
    }

    UserDeletedCard(card_id) -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(
            model.manager,
            board_api.RemoveCard(user_id: user.id(model.user), card_id:),
          )
        })
      #(model, run_cmd)
    }

    UserRevealedBoardContents -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(model.manager, board_api.RevealCardContents)
        })
      #(model, run_cmd)
    }

    UserDraggedCard(card_under_drag) -> {
      #(
        Model(..model, card_under_drag: option.Some(card_under_drag)),
        effect.none(),
      )
    }

    UserHidBoardContents -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(model.manager, board_api.HideCardContents)
        })
      #(model, run_cmd)
    }

    UserDroppedCard(CardDroppedOn(to_card_id)) -> {
      case model.card_under_drag {
        option.None -> #(model, effect.none())
        option.Some(CardUnderDrag(from_card_id)) -> {
          let run_cmd =
            effect.from(fn(_) {
              process.send(
                model.manager,
                board_api.MergeCard(from_card_id, to_card_id),
              )
            })
          #(model, run_cmd)
        }
      }
    }

    UserStartedVoting -> {
      let run_cmd =
        effect.from(fn(_) { process.send(model.manager, board_api.StartVoting) })
      #(model, run_cmd)
    }

    UserStoppedVoting -> {
      let run_cmd =
        effect.from(fn(_) { process.send(model.manager, board_api.StopVoting) })
      #(model, run_cmd)
    }

    UserAddedCardVote(card_id) -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(
            model.manager,
            board_api.Vote(user.id(model.user), card_id),
          )
        })
      #(model, run_cmd)
    }

    UserRemovedCardVote(card_id) -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(
            model.manager,
            board_api.RemoveVote(user.id(model.user), card_id),
          )
        })
      #(model, run_cmd)
    }

    UserRevealedVotes -> {
      let run_cmd =
        effect.from(fn(_) { process.send(model.manager, board_api.RevealVotes) })
      #(model, run_cmd)
    }

    UserHidVotes -> {
      let run_cmd =
        effect.from(fn(_) { process.send(model.manager, board_api.HideVotes) })
      #(model, run_cmd)
    }

    UserSubmittedCountdownTimer(minutes) -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(
            model.manager,
            board_api.StartCountdownTimer(duration: duration.minutes(minutes)),
          )
        })
      #(model, run_cmd)
    }

    UserChangedCountdownTimerInput(minutes) -> {
      #(
        Model(..model, countdown_timer: InputCountdownTimer(minutes)),
        effect.none(),
      )
    }

    UserStoppedCountdownTimer -> {
      let run_cmd =
        effect.from(fn(_) {
          process.send(model.manager, board_api.StopCountdownTimer)
        })
      #(model, run_cmd)
    }

    UserRemovedAlert(index_to_remove) -> {
      let alerts =
        list.index_fold(
          over: model.alerts,
          from: [],
          with: fn(acc, alert, index) {
            case index == index_to_remove {
              True -> acc
              False -> [alert, ..acc]
            }
          },
        )
        |> list.reverse
      #(Model(..model, alerts:), effect.none())
    }

    UserSetSort(sort) -> {
      // This is local state at the moment.
      #(Model(..model, sort:), effect.none())
    }

    AppReceivedSharedMsg(shared_message.ApiReturnedBoardSnapshot(snapshot)) -> {
      let next_countdown_timer = get_countdown_timer_from_snapshot(snapshot)

      let run_cmd = case model.countdown_timer, next_countdown_timer {
        InputCountdownTimer(_), ActiveCountdownTimer(_) -> {
          event.emit("countdown-started", json.object([]))
        }

        ActiveCountdownTimer(_), InputCountdownTimer(_) -> {
          event.emit("countdown-stopped", json.object([]))
        }

        _, _ -> effect.none()
      }
      #(
        Model(
          ..model,
          board: snapshot.board,
          viewer_nicknames_dict: snapshot.viewer_nicknames_dict,
          countdown_timer: next_countdown_timer,
        ),
        run_cmd,
      )
    }

    AppReceivedSharedMsg(shared_message.ApiReturnedError(error)) -> {
      #(
        Model(
          ..model,
          alerts: list.append(model.alerts, [ErrorAlert(message: error)]),
        ),
        effect.none(),
      )
    }
  }
}

fn get_countdown_timer_from_snapshot(snapshot: shared_message.BoardSnapshot) {
  case snapshot.countdown_timer {
    option.Some(timer) -> ActiveCountdownTimer(timer)
    option.None -> InputCountdownTimer(default_countdown_minutes)
  }
}

fn build_view_projections(model: Model) -> BoardView {
  let user_id = user.id(model.user)
  let title = non_empty_string.to_string(board.title(model.board))
  let lanes = model.board |> board.lanes() |> non_empty_list.as_list

  let lanes_view =
    list.map(lanes, fn(lane) {
      let lane_id = lane.id(lane)

      let #(cards, allow_adding) = case board.phase(model.board) {
        board.DraftBoard(cards_dict) -> {
          let mapped =
            project_cards(cards_dict, lane_id, model, user_id, map_draft_card)
          #(mapped, True)
        }
        board.ReviewBoard(cards_dict) -> {
          let mapped =
            project_cards(cards_dict, lane_id, model, user_id, map_review_card)
          #(mapped, False)
        }
        board.VotingBoard(cards_dict) -> {
          let mapped =
            project_cards(cards_dict, lane_id, model, user_id, map_voting_card)
          #(mapped, False)
        }
        board.TallyBoard(cards_dict) -> {
          let mapped =
            project_cards(cards_dict, lane_id, model, user_id, map_tallied_card)
          #(mapped, False)
        }
      }

      LaneView(
        id: lane_id,
        title: lane |> lane.title() |> non_empty_string.to_string(),
        cards:,
        allow_adding:,
        form_version: dict.get(model.form_versions, lane_id) |> result.unwrap(0),
      )
    })

  BoardView(
    title:,
    lanes: lanes_view,
    viewer_nicknames: format_viewer_nicknames(
      model.viewer_nicknames_dict,
      user_id,
    ),
  )
}

/// Places the current users' nickname at the top of the list with an appended
/// `(You)` suffix, and sorts the other users' nicknames in ascending order.
fn format_viewer_nicknames(
  viewer_nicknames_dict: dict.Dict(user.UserId, String),
  user_id: user.UserId,
) {
  let sorted_kv =
    viewer_nicknames_dict
    |> dict.to_list
    |> list.sort(by: fn(a, b) { string.compare(a.1, b.1) })

  case list.key_pop(sorted_kv, user_id) {
    Ok(#(current_user_nickname, other_nicknames)) -> [
      current_user_nickname <> " (You)",
      ..list.map(other_nicknames, fn(kv) { kv.1 })
    ]
    Error(Nil) -> list.map(sorted_kv, fn(kv) { kv.1 })
  }
}

fn project_cards(
  cards_dict: dict.Dict(card.CardId, #(lane.LaneId, card.Card(phase))),
  lane_id: lane.LaneId,
  model: Model,
  user_id: user.UserId,
  mapper: fn(card.Card(phase), lane.LaneId, Model, user.UserId) -> CardView,
) -> List(CardView) {
  dict.values(cards_dict)
  |> list.filter(fn(entry) { entry.0 == lane_id })
  |> list.map(fn(entry) { mapper(entry.1, lane_id, model, user_id) })
  |> maybe_sort_cards(model.sort)
}

fn maybe_sort_cards(cards: List(CardView), sort: Sort) -> List(CardView) {
  list.sort(cards, fn(a, b) {
    let a_id = card_view_id_string(a)
    let b_id = card_view_id_string(b)
    case a, b, sort {
      TalliedCardView(vote_count: a_vote, ..),
        TalliedCardView(vote_count: b_vote, ..),
        PopularFirst
      -> {
        int.compare(a_vote, b_vote)
        |> order.negate()
        |> order.break_tie(with: string.compare(a_id, b_id))
      }

      _, _, _ -> string.compare(a_id, b_id)
    }
  })
}

fn map_draft_card(
  card: card.Card(card.Draft),
  lane_id: lane.LaneId,
  model: Model,
  user_id: user.UserId,
) -> CardView {
  let content = non_empty_string.to_string(card.content(card))
  let card_id = card.id(card)
  let is_editing = set.contains(model.cards_under_edit, #(lane_id, card_id))

  case is_editing {
    True -> EditCardView(id: card.id(card), lane_id:, content:)
    False -> {
      let masked = maybe_mask(user_id, content, card.author_id(card))
      let is_author = card.author_id(card) == user_id
      ShowCardView(id: card.id(card), lane_id:, content: masked, is_author:)
    }
  }
}

fn map_review_card(
  card: card.Card(card.Review),
  lane_id: lane.LaneId,
  _model: Model,
  _user_id: user.UserId,
) -> CardView {
  ReviewCardView(
    id: card.id(card),
    lane_id:,
    content: card |> card.content() |> non_empty_string.to_string(),
  )
}

fn map_voting_card(
  card: card.Card(card.Voting),
  lane_id: lane.LaneId,
  _model: Model,
  user_id: user.UserId,
) -> CardView {
  VotingCardView(
    id: card.id(card),
    lane_id:,
    content: card |> card.content() |> non_empty_string.to_string(),
    voted: card.voted(card, user_id),
  )
}

fn map_tallied_card(
  card: card.Card(card.Tallied),
  lane_id: lane.LaneId,
  _model: Model,
  _user_id: user.UserId,
) -> CardView {
  TalliedCardView(
    id: card.id(card),
    lane_id:,
    content: card |> card.content() |> non_empty_string.to_string(),
    vote_count: card.vote_count(card),
  )
}

fn maybe_mask(
  user_id: user.UserId,
  content: String,
  author_id: user.UserId,
) -> String {
  use <- bool.guard(when: user_id == author_id, return: content)
  content |> string.length() |> string.repeat("*", _)
}

fn view(model: Model) -> Element(Msg) {
  let board_view = build_view_projections(model)

  html.div([], [
    render_alerts(model.alerts),
    html.div([attribute.class("board with-sidebar")], [
      html.div(
        [
          attribute.class("box stack"),
          attribute.data("background", "secondary"),
        ],
        [
          html.section([attribute.class("stack")], [
            html.h3([attribute.class("")], [html.text("Settings")]),
            element.element("root-css-var", [attribute.class("cluster")], [
              html.label([attribute.for("color-scheme")], [
                html.text("Color Scheme"),
              ]),
              html.select(
                [
                  attribute.name("color-scheme"),
                  attribute.data("var", "--color-scheme"),
                ],
                [
                  html.option([attribute.value("light dark")], "System"),
                  html.option([attribute.value("light")], "Light"),
                  html.option([attribute.value("dark")], "Dark"),
                ],
              ),
            ]),
            element.element("root-css-var", [attribute.class("cluster")], [
              html.label([attribute.for("font-family")], [
                html.text("Font Family"),
              ]),
              html.select(
                [
                  attribute.name("font-family"),
                  attribute.data("var", "--font-family"),
                ],
                [
                  html.option([attribute.value("var(--font-system)")], "System"),
                  html.option([attribute.value("var(--font-accent)")], "Accent"),
                  html.option([attribute.value("var(--font-mono)")], "Mono"),
                ],
              ),
            ]),
          ]),
          html.section([attribute.class("stack")], [
            html.h3([attribute.class("")], [html.text("Participants")]),
            ..list.map(board_view.viewer_nicknames, fn(nickname) {
              html.p([], [html.text(nickname)])
            })
          ]),
        ],
      ),
      html.div([attribute.class("stack horizontal-center")], [
        html.div([attribute.class("heading")], [
          html.h1([], [html.text(board_view.title)]),
          case board.phase(model.board) {
            board.DraftBoard(_) ->
              element.element(
                "confirm-action",
                [
                  attribute.attribute(
                    "message",
                    "Are you ready to reveal the board's contents?",
                  ),
                ],
                [
                  html.button(
                    [
                      attribute.class("button"),

                      event.on_click(UserRevealedBoardContents),
                    ],
                    [html.text("Reveal Card Contents")],
                  ),
                ],
              )

            board.ReviewBoard(_) ->
              html.div([attribute.class("cluster")], [
                element.element(
                  "confirm-action",
                  [
                    attribute.attribute(
                      "message",
                      "Are you sure you want to hide contents and go back to draft?",
                    ),
                  ],
                  [
                    html.button(
                      [
                        attribute.class("button"),
                        attribute.data("type", "delete"),
                        event.on_click(UserHidBoardContents),
                      ],
                      [html.text("Hide Content")],
                    ),
                  ],
                ),
                element.element(
                  "confirm-action",
                  [
                    attribute.attribute(
                      "message",
                      "Are you ready to start voting?",
                    ),
                  ],
                  [
                    html.button(
                      [
                        attribute.class("button"),

                        event.on_click(UserStartedVoting),
                      ],
                      [html.text("Start Voting")],
                    ),
                  ],
                ),
              ])

            board.VotingBoard(_) ->
              html.div([attribute.class("cluster")], [
                element.element(
                  "confirm-action",
                  [
                    attribute.attribute(
                      "message",
                      "Are you sure you want to stop voting? This will remove all votes.",
                    ),
                  ],
                  [
                    html.button(
                      [
                        attribute.class("button"),
                        attribute.data("type", "delete"),
                        event.on_click(UserStoppedVoting),
                      ],
                      [html.text("Stop Voting")],
                    ),
                  ],
                ),
                element.element(
                  "confirm-action",
                  [
                    attribute.attribute(
                      "message",
                      "Are you ready to reveal all votes?",
                    ),
                  ],
                  [
                    html.button(
                      [
                        attribute.class("button"),

                        event.on_click(UserRevealedVotes),
                      ],
                      [html.text("Reveal Votes")],
                    ),
                  ],
                ),
              ])

            board.TallyBoard(_) ->
              element.element(
                "confirm-action",
                [
                  attribute.attribute(
                    "message",
                    "Are you sure you want to hide votes?",
                  ),
                ],
                [
                  html.button(
                    [
                      attribute.class("button"),
                      attribute.data("type", "delete"),
                      event.on_click(UserHidVotes),
                    ],
                    [html.text("Hide Votes")],
                  ),
                ],
              )
          },
        ]),
        html.section([attribute.class("tool-bar")], [
          case board.phase(model.board) {
            board.TallyBoard(_) ->
              html.div([attribute.class("sort-select cluster")], [
                html.label([attribute.for("sort-select")], [html.text("Sort")]),
                html.select(
                  [
                    attribute.class("sort-select"),
                    attribute.name("sort-select"),
                    event.on_change(fn(value) {
                      case value {
                        "popular" -> UserSetSort(PopularFirst)
                        _ -> UserSetSort(NoSort)
                      }
                    }),
                  ],
                  [
                    html.option([attribute.value("default")], "Default"),
                    html.option([attribute.value("popular")], "Popular First"),
                  ],
                ),
              ])
            _ ->
              html.div([attribute.class("countdown-timer")], [
                render_countdown_timer(model.countdown_timer),
              ])
          },
        ]),
        html.div(
          [attribute.class("cluster horizontal-center")],
          list.map(board_view.lanes, render_lane),
        ),
      ]),
    ]),
  ])
}

fn render_alerts(alerts: List(Alert)) -> Element(Msg) {
  html.div(
    [attribute.class("stack alerts")],
    list.index_map(alerts, fn(alert, index) {
      html.div([attribute.class("alert"), attribute.role("alert")], [
        html.text(alert.message),
        html.button(
          [
            attribute.class("icon-button"),
            attribute.type_("button"),
            attribute.aria_label("Close"),
            event.on_click(UserRemovedAlert(index)),
          ],
          [icons.icon_x([])],
        ),
      ])
    }),
  )
}

fn render_countdown_timer(countdown_timer: CountdownTimer) -> Element(Msg) {
  case countdown_timer {
    ActiveCountdownTimer(timer) -> {
      let seconds_left =
        duration.to_seconds(timer.duration_remaining(timer))
        |> float.ceiling
        |> float.truncate

      html.div([attribute.class("countdown-timer__timer")], [
        element.element(
          "app-timer",
          [attribute.attribute("seconds", int.to_string(seconds_left))],
          [],
        ),
        html.button(
          [
            attribute.class("button"),
            attribute.type_("button"),
            attribute.data("type", "delete"),
            event.on_click(UserStoppedCountdownTimer),
          ],
          [html.text("Stop Timer")],
        ),
      ])
    }
    InputCountdownTimer(minutes) ->
      html.form(
        [
          attribute.id("countdown-timer-form"),
          attribute.class("countdown-timer__form"),
          event.on_submit(fn(_) { UserSubmittedCountdownTimer(minutes) }),
        ],
        [
          html.input([
            attribute.id("countdown-timer-minutes-input"),
            attribute.type_("number"),
            attribute.min("1"),
            attribute.max("60"),
            attribute.value(int.to_string(minutes)),
            event.on_input(fn(value) {
              case int.parse(value) {
                Ok(minutes) -> UserChangedCountdownTimerInput(minutes)
                Error(_) -> UserChangedCountdownTimerInput(minutes)
              }
            }),
          ]),
          html.label([attribute.for("countdown-timer-minutes-input")], [
            html.text("minutes"),
          ]),

          html.button([attribute.class("button"), attribute.type_("submit")], [
            html.text("Start Timer"),
          ]),
        ],
      )
  }
}

fn render_lane(lane: LaneView) -> Element(Msg) {
  html.div([attribute.class("lane")], [
    html.div([attribute.class("stack")], [
      html.h2([], [html.text(lane.title)]),
      case lane.allow_adding {
        True -> render_add_card(lane.id, lane.form_version)
        False -> element.none()
      },
      case lane.cards {
        [] -> element.none()
        cards ->
          html.div([attribute.class("stack")], list.map(cards, render_card))
      },
    ]),
  ])
}

fn render_add_card(lane_id: lane.LaneId, form_version: Int) -> Element(Msg) {
  let lane.LaneId(lane_id_as_uuid) = lane_id
  let lane_id_as_string = uuid.to_string(lane_id_as_uuid)
  let field_name = lane_id_as_string <> "draft"
  let form_id = "form-" <> int.to_string(form_version)

  element.element("ctrl-submit", [], [
    html.form(
      [
        attribute.class("card"),
        attribute.id(form_id),
        attribute.attribute("data-ctrl-submit", "true"),
        event.on_submit(fn(form_data) {
          let content = case list.key_find(form_data, field_name) {
            Ok(c) -> c
            Error(_) -> ""
          }
          UserAddedCard(lane_id, content:)
        }),
      ],
      [
        html.textarea(
          [
            attribute.id(field_name),
            attribute.name(field_name),
            attribute.aria_label("Draft Card"),
            attribute.required(True),
            attribute.placeholder("Add a card..."),
            attribute.rows(3),
          ],
          "",
        ),
        html.div([attribute.class("card__actions")], [
          html.button([attribute.class("button"), attribute.type_("submit")], [
            html.text("Submit"),
          ]),
        ]),
      ],
    ),
  ])
}

fn render_card(card: CardView) -> Element(Msg) {
  let card.CardId(card_id_as_uuid) = card.id
  let card_id_as_string = uuid.to_string(card_id_as_uuid)

  case card {
    ReviewCardView(id, _, content) ->
      element.element(
        "draggable-item",
        [
          attribute.id("card-" <> card_id_as_string),
          event.on(
            "dragstart",
            decode.success(UserDraggedCard(CardUnderDrag(id))),
          ),
        ],
        [
          element.element("drop-zone", [], [
            element.element(
              "confirm-drop",
              [
                attribute.attribute(
                  "message",
                  "Are you sure you want to merge these cards?",
                ),
                event.on(
                  "card-merged",
                  decode.success(UserDroppedCard(CardDroppedOn(id))),
                ),
              ],
              [
                html.div(
                  [
                    attribute.class("card"),
                  ],
                  [html.p([], [html.text(content)])],
                ),
              ],
            ),
          ]),
        ],
      )
    VotingCardView(id, _, content, voted) ->
      html.div([attribute.class("card")], [
        html.p([], [html.text(content)]),
        html.div([attribute.class("card__actions")], [
          html.div([], [
            html.text(case voted {
              True -> "1"
              False -> "0"
            }),
          ]),
          case voted {
            False ->
              html.button(
                [
                  attribute.class("button"),
                  attribute.class("vote"),
                  event.on_click(UserAddedCardVote(id)),
                ],
                [html.text("Vote")],
              )
            True ->
              html.button(
                [
                  attribute.class("button"),
                  attribute.class("vote"),
                  event.on_click(UserRemovedCardVote(id)),
                ],
                [html.text("Remove Vote")],
              )
          },
        ]),
      ])

    TalliedCardView(_, _, content, vote_count) -> {
      html.div([attribute.class("card")], [
        html.p([], [html.text(content)]),
        html.div([attribute.class("card__actions")], [
          html.div([], [html.text(int.to_string(vote_count) <> " votes")]),
        ]),
      ])
    }

    ShowCardView(id, lane_id, content, is_author) -> {
      let edit_button = case is_author {
        True ->
          html.button(
            [
              attribute.class("button"),
              attribute.class("card__edit"),
              event.on_click(UserSetEditCard(lane_id, id)),
            ],
            [html.text("Edit")],
          )
        False -> element.none()
      }

      let delete_button = case is_author {
        True ->
          element.element(
            "confirm-action",
            [
              attribute.attribute(
                "message",
                "Are you sure you want to delete this card?",
              ),
            ],
            [
              html.button(
                [
                  attribute.class("button"),
                  attribute.data("type", "delete"),
                  event.on_click(UserDeletedCard(id)),
                ],
                [html.text("Delete")],
              ),
            ],
          )

        False -> element.none()
      }

      html.div([attribute.class("card")], [
        html.p([], [html.text(content)]),
        html.div([attribute.class("card__actions")], [
          edit_button,
          delete_button,
        ]),
      ])
    }

    EditCardView(id, lane_id, content) -> {
      let field_name = card_id_as_string <> "edit"
      html.form(
        [
          attribute.class("card"),
          event.on_submit(fn(form_data) {
            let final_content = case list.key_find(form_data, field_name) {
              Ok(c) -> c
              Error(_) -> content
            }
            UserEditedCard(lane_id:, card_id: id, content: final_content)
          }),
        ],
        [
          html.textarea(
            [
              attribute.id(field_name),
              attribute.name(field_name),
              attribute.aria_label("Edit Card"),
              attribute.required(True),
              attribute.placeholder("Edit card.."),
              attribute.rows(3),
            ],
            content,
          ),
          html.div([attribute.class("card__actions")], [
            html.button([attribute.class("button"), attribute.type_("submit")], [
              html.text("Done"),
            ]),
          ]),
        ],
      )
    }
  }
}
