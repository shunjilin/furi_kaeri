import domain/board
import domain/timer
import domain/user
import gleam/dict
import gleam/option

pub type BoardSnapshot {
  BoardSnapshot(
    board: board.Board,
    countdown_timer: option.Option(timer.Timer),
    viewer_nicknames_dict: dict.Dict(user.UserId, String),
  )
}

pub type SharedMsg {
  ApiReturnedBoardSnapshot(BoardSnapshot)
  ApiReturnedError(String)
}
