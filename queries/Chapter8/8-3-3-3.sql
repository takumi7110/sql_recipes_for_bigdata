WITH
/*
閲覧数と購入数を組み合わせたスコアを計算するクエリ
*/
-- 閲覧数と購入数を組み合わせたスコアを計算するクエリ
ratings AS (
  SELECT 
  user_id
  ,product_id
  -- 商品の閲覧数
  ,SUM(CASE WHEN action='view' THEN 1 ELSE 0 END) AS view_count
  -- 商品の購入数
  ,SUM(CASE WHEN action='purchase' THEN 1 ELSE 0 END) AS purchase_count
  -- 閲覧数と購入数を3:7の割合で重み付き平均する
  ,SUM(CASE WHEN action='view' THEN 1 ELSE 0 END) * 0.3 + SUM(CASE WHEN action='purchase' THEN 1 ELSE 0 END) * 0.7 AS score
  FROM action_log
  GROUP BY 
  user_id,product_id
),
/*
- アイテム同士の類似度を計算するために、ユーザーを基準にした正規化を行う
- 2ノルム（ユークリッドノルム）で正規化
*/
-- ユーザー同士の類似度を計算するために、アイテムを基準にした正規化を行う
product_base_normalized_ratings AS (
  SELECT 
   user_id
  ,product
  ,score
  ,SQRT(SUM(score * score) OVER (PARTITION BY product)) AS norm
  ,score / (SQRT(SUM(score * score) OVER (PARTITION BY product))) AS norm_score
FROM ratings
),
/*
類似ユーザーのランキングを計算したら、類似ユーザーが興味のあるアイテム一覧を取得し、アイテムのランキングを作成
*/
-- 上位の類似ユーザーからおすすめのアイテムを取得するクエリ
user_base_normalized_ratings AS (
  -- ユーザーを基準にした正規化を行う
  SELECT 
   user_id
  ,product
  ,score
  -- PARTITION_BY user_id でユーザーごとのベクトルのノルムを計算
  ,SQRT(SUM(score * score) OVER (PARTITION BY user_id)) AS norm
  ,score / (SQRT(SUM(score * score) OVER (PARTITION BY user_id))) AS norm_score
FROM ratings
),
related_users AS (
  -- 傾向の近いユーザーを発見する
  SELECT 
   r1.user_id 
  ,r2.user_id AS related_user
  ,COUNT(r1.product) AS products
  ,SUM(r1.norm_score * r2.norm_score) AS score
  ,ROW_NUMBER() OVER (PARTITION BY r1.user_id ORDER BY SUM(r1.norm_score * r2.norm_score) DESC) AS rank
    FROM 
        user_base_normalized_ratings r1
    JOIN 
        user_base_normalized_ratings r2 
        ON r1.product = r2.product -- AND r1.user_id <> r2.user_id
    WHERE r1.user_id <> r2.user_id -- 上のJOIN条件に入れるのも文法上通るが、パフォーマンスが悪化する場合がある(?)
    GROUP BY r1.user_id, r2.user_id
),
related_user_base_products AS (
  -- 傾向の近いユーザーが購入した商品を抽出する
  SELECT 
   u.user_id
  ,r.product
  ,SUM(u.score * r.norm_score) AS score
  ,ROW_NUMBER() OVER (PARTITION BY u.user_id, r.product ORDER BY SUM(u.score * r.norm_score) DESC) AS rank
  FROM related_users u
  JOIN ratings r ON u.related_user = r.user_id
  WHERE u.rank <= 1 -- 傾向の近いユーザー上位1人までに絞る
GROUP BY u.user_id, r.product
),
/*
ユーザーのアイテム購入数を用いて、すでに購入されているアイテムをフィルタリングするクエリ
未購入の商品の結果に残すため、User to Item結果にLEFT JOINで購入数を結合後、アイテムが0またはNULLのアイテムに絞り込んで、ランキングを作成
*/
-- すでに購入されているアイテムをフィルタするクエリ
SELECT
    p.user_id
    ,p.product
    ,p.score
    ,ROW_NUMBER() OVER (PARTITION BY p.user_id ORDER BY p.score DESC) AS rank
FROM related_user_base_products AS p
    LEFT JOIN 
        ratings AS r1
        ON p.user_id = r1.user_id 
        AND p.product = r1.product
    WHERE 
    -- 対象データがまだ買っていない商品に絞り込む
    COALESCE(r1.purchase_count, 0) = 0
ORDER BY p.user_id
,