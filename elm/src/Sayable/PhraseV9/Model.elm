module Sayable.PhraseV9.Model exposing (Beginning, DecodingTables, Last, Middle, ModelError, Tables, beginning, beginningEnding, beginningText, decoding, firstMiddle, lastEnding, lastText, load, middleEnding, middleText, secondMiddle)

import Array exposing (Array)
import Bitwise
import Bytes exposing (Bytes)
import Bytes.Decode as Decode exposing (Decoder)
import Dict exposing (Dict)
import Result exposing (andThen, fromMaybe)
import Set


type alias ModelError =
    String


type Tables
    = Tables { decode : DecodingTables, render : Graph }


type alias DecodingTables =
    { tokens : Array (Maybe String)
    , beginnings : Array Int
    , middleRows : Array (Array Int)
    , endingRows : Array (Array Int)
    , contextRows : Dict Int Int
    }


type alias ModelHeader =
    { magic : String
    , pairBits : Array Int
    , finalPairByte : Int
    , tripleCount : Int
    }


type alias ModelPrefix =
    { pairBits : Array Int
    , finalPairByte : Int
    , tripleCodes : Array Int
    , referenceBytes : Array Int
    , referenceHighBits : Array Int
    , beginningDeltas : Array Int
    , middleLowBytes : Array Int
    }


type alias ModelSections =
    { prefix : ModelPrefix
    , middleHighBits : Array Int
    , endingRows : Array (Array Int)
    }


{-| Decode and validate model bytes, returning an error for malformed or invalid input. -}
load : Bytes -> Result ModelError Tables
load bytes =
    Decode.decode (modelDecoder (Bytes.width bytes)) bytes
        |> Maybe.withDefault (Err "Unable to decode model bytes")


{-| Decode the requested number of entries into an array. -}
readArray : Int -> Decoder entry -> Decoder (Array entry)
readArray count decodeEntry =
    Decode.loop ( count, [] )
        (\( remaining, items ) ->
            if remaining == 0 then
                Decode.succeed (Decode.Done (Array.fromList (List.reverse items)))

            else
                Decode.map (\item -> Decode.Loop ( remaining - 1, item :: items )) decodeEntry
        )


{-| Decode the model header and then validate and decode its body. -}
modelDecoder : Int -> Decoder (Result ModelError Tables)
modelDecoder width =
    Decode.map4 ModelHeader
        (Decode.string 10)
        (readArray 84 Decode.unsignedInt8)
        Decode.unsignedInt8
        Decode.unsignedInt8
        |> Decode.andThen (decodeModelBody width)


{-| Reject an invalid header or length, or decode the model sections. -}
decodeModelBody : Int -> ModelHeader -> Decoder (Result ModelError Tables)
decodeModelBody width header =
    if header.magic /= "\u{0009}phrase-v9" then
        Decode.succeed (Err "Invalid model header")

    else if Bitwise.and 128 header.finalPairByte == 0 then
        Decode.succeed (Err "Invalid sparse model marker")

    else if width /= 81504 + 2 * header.tripleCount then
        Decode.succeed (Err ("Invalid model length: expected " ++ String.fromInt (81504 + 2 * header.tripleCount) ++ " bytes, received " ++ String.fromInt width))

    else
        Decode.map5
            (\tripleCodes referenceBytes referenceHighBits beginningDeltas middleLowBytes ->
                { pairBits = header.pairBits
                , finalPairByte = header.finalPairByte
                , tripleCodes = tripleCodes
                , referenceBytes = referenceBytes
                , referenceHighBits = referenceHighBits
                , beginningDeltas = beginningDeltas
                , middleLowBytes = middleLowBytes
                }
            )
            (readArray header.tripleCount (Decode.unsignedInt16 Bytes.BE))
            (readArray 1024 Decode.unsignedInt8)
            (readArray 256 Decode.unsignedInt8)
            (readArray 256 Decode.unsignedInt8)
            (readArray 49152 Decode.unsignedInt8)
            |> Decode.andThen decodeModelRows


{-| Decode the remaining rows and build the validated model. -}
decodeModelRows : ModelPrefix -> Decoder (Result ModelError Tables)
decodeModelRows prefix =
    Decode.map2
        (\middleHighBits endingRows -> build { prefix = prefix, middleHighBits = middleHighBits, endingRows = endingRows })
        (readArray 6144 Decode.unsignedInt8)
        (readArray 768 (readArray 32 (Decode.map ((+) 256) Decode.unsignedInt8)))


{-| Read a required model byte or report its section and index. -}
requiredByte : String -> Int -> Array Int -> Result ModelError Int
requiredByte section index bytes =
    Array.get index bytes
        |> fromMaybe ("Missing byte in " ++ section ++ " at index " ++ String.fromInt index)


{-| Convert a numeric code to a two-letter spelling, or a three-letter spelling for other sizes. -}
spelling : Int -> Int -> String
spelling size code =
    if size == 2 then
        String.fromList [ Char.fromCode (97 + code // 26), Char.fromCode (97 + modBy 26 code) ]

    else
        String.fromList [ Char.fromCode (97 + code // 676), Char.fromCode (97 + modBy 26 (code // 26)), Char.fromCode (97 + modBy 26 code) ]


{-| Assemble packed model IDs without substituting missing bytes. -}
build : ModelSections -> Result ModelError Tables
build { prefix, middleHighBits, endingRows } =
    let
        readReference ( index, lowByte ) =
            requiredByte "token reference high bits" (index // 4) prefix.referenceHighBits
                |> Result.map (\highByte -> lowByte + 256 * Bitwise.and 3 (Bitwise.shiftRightZfBy (2 * modBy 4 index) highByte))

        readMiddle ( index, lowByte ) =
            requiredByte "middle high bits" (index // 8) middleHighBits
                |> Result.map (\highByte -> 512 + lowByte + 256 * Bitwise.and 1 (Bitwise.shiftRightZfBy (modBy 8 index) highByte))
    in
    Result.map2 Tuple.pair
        (traverse readReference (Array.toIndexedList prefix.referenceBytes))
        (traverse readMiddle (Array.toIndexedList prefix.middleLowBytes))
        |> andThen (\( references, middles ) -> buildTables prefix references (Array.fromList middles) endingRows)


{-| Validate decoded token pools, references, and rows, then build the codec tables. -}
buildTables : ModelPrefix -> List Int -> Array Int -> Array (Array Int) -> Result ModelError Tables
buildTables prefix references middles endingRows =
    let
        pairCodes =
            prefix.pairBits
                |> Array.push prefix.finalPairByte
                |> Array.toIndexedList
                |> List.concatMap
                    (\( byteIndex, byte ) ->
                        List.range 0 (if byteIndex == 84 then 3 else 7)
                            |> List.filter (\bit -> Bitwise.and byte (Bitwise.shiftLeftBy bit 1) /= 0)
                            |> List.map (\bit -> byteIndex * 8 + bit)
                    )

        tripleCodes =
            Array.toList prefix.tripleCodes

        pool =
            Array.fromList (List.map (spelling 2) pairCodes ++ List.map (spelling 3) tripleCodes)

        tokens =
            Array.fromList (List.map (\reference -> Array.get reference pool) references)

        beginnings =
            Array.indexedMap (\index delta -> modBy 256 (index + delta)) prefix.beginningDeltas

        middleRows =
            Array.initialize 768 (\row -> Array.slice (row * 64) ((row + 1) * 64) middles)

        validToken ( i, text ) =
            case text of
                Nothing ->
                    True

                Just value ->
                    String.length value == 2 || (i >= 256 && i < 512 && String.length value == 3)

        validRows =
            List.map2 (\middleRow endingRow -> prefixFree tokens (Array.toList middleRow ++ Array.toList endingRow))
                (Array.toList middleRows)
                (Array.toList endingRows)

        firstInvalidReference =
            references |> List.indexedMap Tuple.pair |> List.filter (\( _, reference ) -> reference /= 1023 && reference >= Array.length pool) |> List.head

        firstInvalidToken =
            Array.toIndexedList tokens |> List.filter (not << validToken) |> List.head


        firstInvalidTriple =
            List.filter (\i -> i >= 17576) tripleCodes |> List.head
    in
    if Bitwise.and 112 prefix.finalPairByte /= 0 then
        Err "Invalid token pool: reserved pair bits are set"

    else if not (strictlyIncreasing tripleCodes) then
        Err "Invalid token pool: triple codes are not strictly increasing"

    else
        case ( firstInvalidTriple, firstInvalidReference, firstInvalidToken ) of
            ( Just code, _, _ ) ->
                Err ("Invalid token pool: triple code " ++ String.fromInt code ++ " is out of range")

            ( _, Just ( i, reference ), _ ) ->
                Err ("Invalid token reference at index " ++ String.fromInt i ++ ": " ++ String.fromInt reference ++ " (pool size " ++ String.fromInt (Array.length pool) ++ ")")

            ( _, _, Just ( i, _ ) ) ->
                Err ("Invalid token at index " ++ String.fromInt i ++ ": expected a two-letter token")

            _ ->
                if not (prefixFree tokens (Array.toList beginnings)) then
                    Err "Invalid beginnings: tokens are not prefix-free"

                else
                    case validRows |> List.indexedMap Tuple.pair |> List.filter (not << Tuple.second) |> List.head of
                        Just ( row, _ ) ->
                            Err ("Invalid context row " ++ String.fromInt row ++ ": tokens are not prefix-free")

                        Nothing ->
                            let
                                contextRows =
                                    Array.toList beginnings ++ List.range 512 1023 |> List.indexedMap (\i token -> ( token, i )) |> Dict.fromList
                            in
                            compileRender
                                { tokens = tokens
                                , beginnings = beginnings
                                , middleRows = middleRows
                                , endingRows = endingRows
                                , contextRows = contextRows
                                }
                                |> andThen
                                    (\render ->
                                        let
                                            referenced =
                                                references |> List.filter ((/=) 1023) |> Set.fromList

                                            orphan =
                                                Array.toIndexedList pool |> List.filter (\( index, _ ) -> not (Set.member index referenced)) |> List.head
                                        in
                                        case orphan of
                                            Just ( _, token ) ->
                                                Err ("Invalid token pool: unreferenced spelling " ++ token)

                                            Nothing ->
                                                Ok
                                                    (Tables
                                                        { decode =
                                                            { tokens = tokens
                                                            , beginnings = beginnings
                                                            , middleRows = middleRows
                                                            , endingRows = endingRows
                                                            , contextRows = contextRows
                                                            }
                                                        , render = render
                                                        }
                                                    )
                                    )


{-| Check that each integer is greater than the previous one. -}
strictlyIncreasing : List Int -> Bool
strictlyIncreasing values =
    case values of
        a :: b :: rest ->
            a < b && strictlyIncreasing (b :: rest)

        _ ->
            True


{-| Check that the referenced, present token strings are pairwise prefix-free. -}
prefixFree : Array (Maybe String) -> List Int -> Bool
prefixFree tokens ids =
    let
        check words =
            case words of
                a :: b :: rest ->
                    not (String.startsWith a b) && check (b :: rest)

                _ ->
                    True
    in
    ids |> List.filterMap (\i -> Array.get i tokens |> Maybe.withDefault Nothing) |> List.sort |> check


type Beginning
    = Beginning First


type Middle
    = Middle Next


type Last
    = Last Leaf

type Graph
    = Graph (Choices First)


type Choices choice
    = Choice choice
    | Branch Int (Choices choice) (Choices choice)


type alias Leaf =
    { text : String, endings : Choices String }


type alias Next =
    { leaf : Leaf, middles : Choices Leaf }


type alias First =
    { leaf : Leaf, middles : Choices Next }


type alias Source =
    { tokens : Array (Maybe String)
    , beginnings : Array Int
    , middleRows : Array (Array Int)
    , endingRows : Array (Array Int)
    , contextRows : Dict Int Int
    }


{-| Build the finite rendering graph, returning an error for missing or invalid entries and rows. -}
compileRender : Source -> Result String Graph
compileRender source =
    let
        tokenText id =
            Array.get id source.tokens |> Maybe.withDefault Nothing |> fromMaybe ("missing token " ++ String.fromInt id)

        middleChoices count token =
            Dict.get token source.contextRows
                |> fromMaybe ("missing context for token " ++ String.fromInt token)
                |> andThen (\context -> renderRow 64 context source.middleRows)
                |> Result.map (List.take count)

        leaf token =
            Result.map2 Tuple.pair
                (tokenText token)
                (Dict.get token source.contextRows |> fromMaybe ("missing context for token " ++ String.fromInt token))
                |> andThen
                    (\( text, context ) ->
                        renderRow 32 context source.endingRows
                            |> andThen (traverse tokenText)
                            |> andThen (buildChoices "endings" 32)
                            |> Result.map (\endings -> { text = text, endings = endings })
                    )

        choices count token available =
            middleChoices count token
                |> andThen (traverse (\id -> Dict.get id available |> fromMaybe ("invalid middle token " ++ String.fromInt id)))
                |> andThen (buildChoices "middles" count)

        next leaves token =
            Dict.get token leaves
                |> fromMaybe ("invalid middle token " ++ String.fromInt token)
                |> andThen (\tokenLeaf -> choices 32 token leaves |> Result.map (\middles -> { leaf = tokenLeaf, middles = middles }))

        first nexts token =
            leaf token
                |> andThen (\tokenLeaf -> choices 64 token nexts |> Result.map (\middles -> { leaf = tokenLeaf, middles = middles }))

        collect count ids =
            traverse (middleChoices count) ids |> Result.map (Set.fromList << List.concat)
    in
    if Array.length source.beginnings /= 256 then
        Err "Invalid beginning row length"

    else
        collect 64 (Array.toList source.beginnings)
            |> andThen
                (\firstIds ->
                    collect 32 (Set.toList firstIds)
                        |> Result.map (\secondIds -> { firstMiddleIds = firstIds, reachableMiddleIds = Set.union firstIds secondIds })
                )
            |> andThen
                (\middleIds ->
                    let
                        contexts =
                            Array.toList source.beginnings ++ Set.toList middleIds.reachableMiddleIds
                    in
                    traverse
                        (\id ->
                            Dict.get id source.contextRows
                                |> fromMaybe ("missing context for token " ++ String.fromInt id)
                                |> andThen (\context -> renderRow 32 context source.endingRows)
                        )
                        contexts
                        |> Result.map (\endings -> { middleIds = middleIds, reachable = Set.fromList (contexts ++ List.concat endings) })
                )
            |> andThen
                (\graphIds ->
                    let
                        unusedPresent =
                            List.range 0 1023
                                |> List.filter (\id -> not (Set.member id graphIds.reachable) && (Array.get id source.tokens |> Maybe.withDefault Nothing) /= Nothing)
                    in
                    case List.head unusedPresent of
                        Just id ->
                            Err ("Invalid model: unused " ++ (if id < 256 then "beginning" else if id < 512 then "ending" else "middle") ++ " token " ++ String.fromInt id ++ " is present")

                        Nothing ->
                            Ok graphIds.middleIds
                )
            |> andThen
                (\middleIds ->
                    traverse (\id -> leaf id |> Result.map (Tuple.pair id)) (Set.toList middleIds.reachableMiddleIds)
                        |> Result.map (\leaves -> { firstMiddleIds = middleIds.firstMiddleIds, leaves = Dict.fromList leaves })
                )
            |> andThen
                (\compiled ->
                    traverse (\id -> next compiled.leaves id |> Result.map (Tuple.pair id)) (Set.toList compiled.firstMiddleIds)
                        |> Result.map Dict.fromList
                )
            |> andThen (\nexts -> traverse (first nexts) (Array.toList source.beginnings))
            |> andThen (buildChoices "beginnings" 256)
            |> Result.map Graph


{-| Build a complete binary choice tree from a power-of-two number of entries. -}
buildChoices : String -> Int -> List choice -> Result String (Choices choice)
buildChoices row width choices =
    case ( width, choices ) of
        ( 1, [ choice ] ) ->
            Ok (Choice choice)

        ( 1, _ ) ->
            Err ("Invalid " ++ row ++ " choice count")

        _ ->
            let
                half =
                    width // 2
            in
            Result.map2 (Branch half)
                (buildChoices row half (List.take half choices))
                (buildChoices row half (List.drop half choices))


{-| Select a leaf by following the digit bits from most to least significant. -}
selectChoice : Int -> Choices choice -> choice
selectChoice digit choices =
    case choices of
        Choice choice ->
            choice

        Branch mask zero one ->
            if Bitwise.and mask digit == 0 then
                selectChoice digit zero

            else
                selectChoice digit one


{-| Return a context row as a list, or an error if it is missing or has the wrong length. -}
renderRow : Int -> Int -> Array (Array a) -> Result String (List a)
renderRow expected index rows =
    Array.get index rows
        |> fromMaybe ("missing context row " ++ String.fromInt index)
        |> andThen
            (\values ->
                if Array.length values == expected then
                    Ok (Array.toList values)

                else
                    Err ("invalid context row length " ++ String.fromInt index)
            )


{-| Apply a result-producing function to each item, returning an error if any application fails. -}
traverse : (a -> Result x b) -> List a -> Result x (List b)
traverse f =
    List.foldr (\item acc -> Result.map2 (::) (f item) acc) (Ok [])



{-| Expose the decoding tables from a validated model. -}
decoding : Tables -> DecodingTables
decoding (Tables tables) =
    tables.decode


{-| Select a beginning using the low eight bits of the digit. -}
beginning : Int -> Tables -> Beginning
beginning index (Tables tables) =
    case tables.render of
        Graph values ->
            Beginning (selectChoice index values)


{-| Return the text of a beginning token. -}
beginningText : Beginning -> String
beginningText (Beginning first) =
    first.leaf.text


{-| Return the text of a first middle token. -}
middleText : Middle -> String
middleText (Middle next) =
    next.leaf.text


{-| Return the text of a second middle token. -}
lastText : Last -> String
lastText (Last leaf) =
    leaf.text


{-| Select an ending after a beginning using the low five bits. -}
beginningEnding : Int -> Beginning -> String
beginningEnding index (Beginning first) =
    selectChoice index first.leaf.endings


{-| Select an ending after a first middle using the low five bits. -}
middleEnding : Int -> Middle -> String
middleEnding index (Middle next) =
    selectChoice index next.leaf.endings


{-| Select an ending after a second middle using the low five bits. -}
lastEnding : Int -> Last -> String
lastEnding index (Last leaf) =
    selectChoice index leaf.endings


{-| Select a first middle after a beginning using the low six bits. -}
firstMiddle : Int -> Beginning -> Middle
firstMiddle index (Beginning first) =
    Middle (selectChoice index first.middles)


{-| Select a second middle after a first middle using the low five bits. -}
secondMiddle : Int -> Middle -> Last
secondMiddle index (Middle next) =
    Last (selectChoice index next.middles)
