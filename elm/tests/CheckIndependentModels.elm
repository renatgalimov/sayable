port module CheckIndependentModels exposing (main)

import Bytes.Encode as Bytes
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9 as PhraseV9


port results : Encode.Value -> Cmd msg


type alias Flags =
    { first : List Int, ending : List Int, middle : List Int }


main : Program Flags () Never
main =
    Platform.worker
        { init = \flags -> ( (), results (check flags) )
        , update = \message _ -> never message
        , subscriptions = \_ -> Sub.none
        }


check : Flags -> Encode.Value
check flags =
    let
        load values =
            PhraseV9.loadModel (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 values)))

        zero =
            PhraseV9.fromWords { high = 0, low = 0 }
    in
    case ( zero, ( load flags.first, load flags.ending, load flags.middle ) ) of
        ( Ok value, ( Ok first, Ok ending, Ok middle ) ) ->
            case ( PhraseV9.encode first value, PhraseV9.encode ending value, PhraseV9.encode middle value ) of
                ( Ok firstPhrase, Ok endingPhrase, Ok middlePhrase ) ->
                    Encode.object
                        [ ( "first", Encode.string firstPhrase )
                        , ( "ending", Encode.string endingPhrase )
                        , ( "middle", Encode.string middlePhrase )
                        , ( "firstAgain", Encode.bool (PhraseV9.encode first value == Ok firstPhrase) )
                        , ( "endingAgain", Encode.bool (PhraseV9.encode ending value == Ok endingPhrase) )
                        , ( "firstDecodes", Encode.bool (PhraseV9.decode first firstPhrase == Ok value) )
                        , ( "endingDecodes", Encode.bool (PhraseV9.decode ending endingPhrase == Ok value) )
                        , ( "middleDecodes", Encode.bool (PhraseV9.decode middle middlePhrase == Ok value) )
                        ]

                _ ->
                    Encode.string "encode failed"

        _ ->
            Encode.string "load failed"
