-- Corrige alimentos importados com os valores de 100 g gravados como se fossem
-- da porção (base_amount). O site do mercado mostra "Porção de 12 g" mas, em
-- alguns produtos, a tabela é por 100 g. A porção (base_amount) não muda; os
-- nutrientes passam a ser os dela. O Leite Ninho tinha o valor de 100 ml de
-- leite preparado (metade da porção de 25 g).
--
-- Já aplicado no banco em 2026-12-27. Os valores são absolutos, então pode rodar
-- de novo; faça isso se reaplicar algum arquivo de migrations/nutrition/, que
-- traz os valores antigos.

begin;

-- Amendoim Crocante Salgado Yoki Pacote 420g (por 25 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 1.8250),
    ('calories', 122.7500),
    ('carbohydrates', 10.5000),
    ('fat', 6.7500),
    ('fiber', 1.4750),
    ('protein', 5.0000),
    ('saturatedFat', 1.1750),
    ('sodium', 140.5000),
    ('sugar', 2.2000),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = '6a8f2144-a7d3-5657-a738-c605b42b662f' and n.nutrient_id = v.nutrient_id;

-- Amendoim Japonês Elma Chips Pacote 145G (por 25 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 1.8000),
    ('calories', 126.7500),
    ('carbohydrates', 9.7500),
    ('fat', 7.7500),
    ('fiber', 1.5000),
    ('protein', 4.5000),
    ('saturatedFat', 1.0000),
    ('sodium', 132.2500),
    ('sugar', 2.4250),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = 'aba23a32-27ed-5a4c-88ec-257ff9d35fcd' and n.nutrient_id = v.nutrient_id;

-- Batata Palha Extrafina Yoki Sachê 100g (por 25 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 146.2500),
    ('carbohydrates', 10.0000),
    ('fat', 11.2500),
    ('fiber', 0.8250),
    ('protein', 1.2250),
    ('saturatedFat', 4.7500),
    ('sodium', 53.7500),
    ('sugar', 0.5500),
    ('transFat', 0.1000)
  ) as v(nutrient_id, amount)
 where n.food_id = '86a446af-6155-557f-87f5-9546da40a11a' and n.nutrient_id = v.nutrient_id;

-- Batata Palha Tradicional Yoki Sachê 105g (por 25 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 139.5000),
    ('carbohydrates', 11.0000),
    ('fat', 10.0000),
    ('fiber', 0.9000),
    ('protein', 1.3500),
    ('saturatedFat', 4.2500),
    ('sodium', 53.7500),
    ('sugar', 0.6000),
    ('transFat', 0.1000)
  ) as v(nutrient_id, amount)
 where n.food_id = '38a41000-8c47-548b-ac57-220bfc1c7bf4' and n.nutrient_id = v.nutrient_id;

-- Chocolate Branco Lacta Laka Pacote 28g (por 28 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 12.0400),
    ('calories', 151.4800),
    ('carbohydrates', 16.8000),
    ('fat', 8.6800),
    ('fiber', 0.0000),
    ('protein', 1.5400),
    ('saturatedFat', 5.0400),
    ('sodium', 40.3200),
    ('sugar', 16.8000),
    ('transFat', 0.0840)
  ) as v(nutrient_id, amount)
 where n.food_id = '90a26f8f-d008-5abf-bcc2-9022e7b73209' and n.nutrient_id = v.nutrient_id;

-- Chocolate Branco Lacta Laka Pacote 80g (por 25 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 10.7500),
    ('calories', 135.2500),
    ('carbohydrates', 15.0000),
    ('fat', 7.7500),
    ('fiber', 0.0000),
    ('protein', 1.3750),
    ('saturatedFat', 4.5000),
    ('sodium', 36.0000),
    ('sugar', 15.0000),
    ('transFat', 0.0750)
  ) as v(nutrient_id, amount)
 where n.food_id = 'f84086b7-c47c-53cc-a602-afb01ab86318' and n.nutrient_id = v.nutrient_id;

-- Creme De Leite Piracanjuba 200g (por 15 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 24.9000),
    ('carbohydrates', 0.6900),
    ('fat', 2.2500),
    ('fiber', 0.0000),
    ('protein', 0.4650),
    ('saturatedFat', 1.3950),
    ('sodium', 12.0000),
    ('sugar', 0.6900),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = '30f9c41c-fa8c-5ace-92b0-40b98f00ce13' and n.nutrient_id = v.nutrient_id;

-- Creme de Avelã Nutella Pote 140g (por 20 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('calories', 107.0000),
    ('carbohydrates', 12.0000),
    ('fat', 6.2000),
    ('fiber', 0.6000),
    ('protein', 1.3000),
    ('saturatedFat', 2.1000),
    ('sodium', 8.4000),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = '912e5910-2978-50ba-a630-2f9d0ba19c23' and n.nutrient_id = v.nutrient_id;

-- Farofa de Mandioca Tradicional Yoki Pacote 400g (por 35 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('calories', 131.9500),
    ('carbohydrates', 25.5500),
    ('fat', 1.0500),
    ('fiber', 1.7850),
    ('protein', 0.5600),
    ('saturatedFat', 1.2950),
    ('sodium', 64.4000)
  ) as v(nutrient_id, amount)
 where n.food_id = '2b7fdea7-7ece-5f09-83e6-5f07d9473887' and n.nutrient_id = v.nutrient_id;

-- Hambúrguer de Carne de Frango e Bovina Perdigão Pacote 56g (por 56 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 81.2000),
    ('carbohydrates', 0.7840),
    ('fat', 4.9280),
    ('fiber', 0.5600),
    ('protein', 8.4000),
    ('saturatedFat', 1.6240),
    ('sodium', 392.0000),
    ('sugar', 0.0000),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = '3c741ad6-d762-575c-bd30-bf43c724afce' and n.nutrient_id = v.nutrient_id;

-- Leite Em Pó Nestlé Ninho 380g Integral Instantâneo (por 25 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calcium', 382.0000),
    ('calories', 126.0000),
    ('carbohydrates', 9.4000),
    ('fat', 6.8000),
    ('fiber', 0.0000),
    ('iron', 2.8000),
    ('protein', 6.4000),
    ('saturatedFat', 4.4000),
    ('sodium', 98.0000),
    ('sugar', 9.0000),
    ('transFat', 0.2000),
    ('vitaminA', 200.0000),
    ('vitaminC', 19.0000),
    ('vitaminD', 2.8000),
    ('vitaminE', 3.8000),
    ('zinc', 2.2000)
  ) as v(nutrient_id, amount)
 where n.food_id = 'd0bc31cb-510f-5aeb-8be5-7922e4e9413b' and n.nutrient_id = v.nutrient_id;

-- Macarrão com Ovos Penne Rigate Barilla Pacote 500g (por 80 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 283.2000),
    ('carbohydrates', 58.4000),
    ('fat', 1.2800),
    ('fiber', 1.6800),
    ('protein', 9.6000),
    ('saturatedFat', 0.3200),
    ('sodium', 0.0000),
    ('sugar', 2.4800),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = 'b339adcc-404c-580d-8473-84e45f5fd948' and n.nutrient_id = v.nutrient_id;

-- Maionese Heinz Tradicional 390g (por 12 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.2400),
    ('calories', 75.4800),
    ('carbohydrates', 0.3120),
    ('fat', 8.1600),
    ('fiber', 0.0000),
    ('protein', 0.1680),
    ('saturatedFat', 1.5600),
    ('sodium', 70.8000),
    ('sugar', 0.2520),
    ('transFat', 0.1200)
  ) as v(nutrient_id, amount)
 where n.food_id = 'ed19bd6c-c3ec-53cb-a8d4-0c16af17101b' and n.nutrient_id = v.nutrient_id;

-- Mistura para Bolo Brownie Dona Benta Delícias Sachê 450g (por 42 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 19.7400),
    ('carbohydrates', 26.8800),
    ('fat', 7.1400),
    ('fiber', 1.3020),
    ('protein', 2.8980),
    ('saturatedFat', 1.3440),
    ('sodium', 66.7800),
    ('sugar', 19.7400),
    ('transFat', 1.8060)
  ) as v(nutrient_id, amount)
 where n.food_id = 'a76a7902-df0f-5d5f-9250-6330643e53bd' and n.nutrient_id = v.nutrient_id;

-- Mistura para Bolo de Chocolate com Avelã Dona Benta Pacote 450g (por 38 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 11.4000),
    ('calories', 129.5800),
    ('carbohydrates', 19.3800),
    ('fat', 4.5600),
    ('fiber', 0.9500),
    ('protein', 2.7360),
    ('saturatedFat', 0.9880),
    ('sodium', 138.7000),
    ('sugar', 11.4000),
    ('transFat', 0.6080)
  ) as v(nutrient_id, amount)
 where n.food_id = '15d9a0f2-aaea-50dd-bd5e-e9d20271a33f' and n.nutrient_id = v.nutrient_id;

-- Molho Especial para Yakissoba SAKURA 500ml (por 10 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.6800),
    ('calories', 4.7000),
    ('carbohydrates', 1.1000),
    ('protein', 0.0700),
    ('sodium', 263.3000),
    ('sugar', 0.6800)
  ) as v(nutrient_id, amount)
 where n.food_id = '3ebd32af-12ce-5f1d-b3d4-d74c132ecc6a' and n.nutrient_id = v.nutrient_id;

-- Ovo, galinha, inteiro, cozido, frito (por 45 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedVitaminB12', 0.0000),
    ('addedVitaminE', 0.0000),
    ('ala', 0.0617),
    ('alanine', 0.3578),
    ('alcohol', 0.0000),
    ('alphaCarotene', 0.0000),
    ('alphaTocotrienol', 0.0270),
    ('arachidicAcid', 0.0014),
    ('arachidonicAcid', 0.0914),
    ('arginine', 0.3992),
    ('ash', 0.5670),
    ('asparticAcid', 0.6471),
    ('betaCarotene', 15.7500),
    ('betaCryptoxanthin', 4.5000),
    ('betaTocopherol', 0.0090),
    ('betaTocotrienol', 0.0000),
    ('betaine', 0.1350),
    ('butyricAcid', 0.0018),
    ('caffeine', 0.0000),
    ('calcium', 27.9000),
    ('calories', 88.2000),
    ('capricAcid', 0.0027),
    ('caproicAcid', 0.0000),
    ('caprylicAcid', 0.0018),
    ('carbohydrates', 0.3735),
    ('cholesterol', 180.4500),
    ('choline', 142.6950),
    ('copper', 0.0351),
    ('cysteine', 0.1323),
    ('deltaTocopherol', 0.0270),
    ('deltaTocotrienol', 0.0000),
    ('dha', 0.0284),
    ('dihydrophylloquinone', 0.0450),
    ('dpa', 0.0032),
    ('epa', 0.0000),
    ('erucicAcid', 0.0000),
    ('fat', 6.6780),
    ('fiber', 0.0000),
    ('fluoride', 0.5400),
    ('folateDfe', 22.9500),
    ('folicAcid', 0.0000),
    ('foodFolate', 22.9500),
    ('fructose', 0.0000),
    ('gadoleicAcid', 0.0131),
    ('galactose', 0.0000),
    ('gammaTocopherol', 0.2430),
    ('gammaTocotrienol', 0.0045),
    ('glucose', 0.1800),
    ('glutamicAcid', 0.8177),
    ('glycine', 0.2102),
    ('heptadecanoicAcid', 0.0104),
    ('histidine', 0.1508),
    ('iron', 0.8505),
    ('isoleucine', 0.3276),
    ('kilojoules', 369.4500),
    ('lactose', 0.0000),
    ('lauricAcid', 0.0000),
    ('leucine', 0.5297),
    ('linoleicAcid', 1.2515),
    ('luteinZeaxanthin', 244.3500),
    ('lycopene', 0.0000),
    ('lysine', 0.4451),
    ('magnesium', 5.8500),
    ('maltose', 0.0000),
    ('manganese', 0.0135),
    ('methionine', 0.1850),
    ('monosaccharides', 0.1800),
    ('monounsaturatedFat', 2.7819),
    ('myristicAcid', 0.0212),
    ('oleicAcid', 2.6568),
    ('palmiticAcid', 1.3293),
    ('palmitoleicAcid', 0.1026),
    ('parinaricAcid', 0.0000),
    ('phenylalanine', 0.3312),
    ('phosphorus', 96.7500),
    ('polyunsaturatedFat', 1.4630),
    ('potassium', 68.4000),
    ('proline', 0.2511),
    ('protein', 6.1245),
    ('retinol', 97.2000),
    ('saturatedFat', 1.9454),
    ('selenium', 14.8950),
    ('serine', 0.4730),
    ('sodium', 93.1500),
    ('stearicAcid', 0.5706),
    ('sucrose', 0.0000),
    ('theobromine', 0.0000),
    ('threonine', 0.2709),
    ('transFat', 0.0185),
    ('tryptophan', 0.0815),
    ('tyrosine', 0.2435),
    ('valine', 0.4185),
    ('vitaminA', 98.5500),
    ('vitaminAIu', 354.1500),
    ('vitaminB1', 0.0198),
    ('vitaminB12', 0.4365),
    ('vitaminB2', 0.2228),
    ('vitaminB3', 0.0369),
    ('vitaminB5', 0.7470),
    ('vitaminB6', 0.0828),
    ('vitaminB9', 22.9500),
    ('vitaminC', 0.0000),
    ('vitaminD', 0.9900),
    ('vitaminD3', 0.9900),
    ('vitaminDIu', 39.6000),
    ('vitaminE', 0.5895),
    ('vitaminK', 2.5200),
    ('water', 31.2615),
    ('zinc', 0.6255)
  ) as v(nutrient_id, amount)
 where n.food_id = '15cc7547-662d-55bf-803c-bf16bd4455aa' and n.nutrient_id = v.nutrient_id;

-- Pack Biscoito Original Club Social Pacote 144g 6 Unidades (por 24 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 1.8000),
    ('calories', 108.2400),
    ('carbohydrates', 15.1200),
    ('fat', 4.3200),
    ('fiber', 0.5280),
    ('protein', 1.9440),
    ('saturatedFat', 0.9840),
    ('sodium', 182.1600),
    ('sugar', 1.9200),
    ('transFat', 0.0480)
  ) as v(nutrient_id, amount)
 where n.food_id = '4371eb74-4cd9-5aa4-bfb5-c0d67ae23f1f' and n.nutrient_id = v.nutrient_id;

-- Picolé Kitkat Nestlé Caixa 244g Leve Mais Pague Menos (por 61 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 15.2500),
    ('calories', 218.3800),
    ('carbohydrates', 20.1300),
    ('fat', 14.0300),
    ('fiber', 0.6100),
    ('protein', 2.6230),
    ('saturatedFat', 7.9300),
    ('sodium', 40.8700),
    ('sugar', 17.6900),
    ('transFat', 0.1830)
  ) as v(nutrient_id, amount)
 where n.food_id = '1922c738-5e63-5d1f-9063-93504d011f4d' and n.nutrient_id = v.nutrient_id;

-- Pão de Forma Tradicional Visconti Pacote 400g (por 50 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 1.9000),
    ('calories', 137.5000),
    ('carbohydrates', 25.0000),
    ('cholesterol', 0.0000),
    ('fat', 2.1500),
    ('fiber', 1.2500),
    ('monounsaturatedFat', 0.2500),
    ('polyunsaturatedFat', 0.2500),
    ('protein', 4.5000),
    ('saturatedFat', 0.6000),
    ('sodium', 237.0000),
    ('sugar', 5.5000),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = 'e2c0a278-011b-5ca1-bd41-74bcb58e261d' and n.nutrient_id = v.nutrient_id;

-- Queijo, cheddar (fatia) (por 38 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedVitaminB12', 0.0000),
    ('addedVitaminE', 0.0000),
    ('ala', 0.1387),
    ('alanine', 0.2671),
    ('alcohol', 0.0000),
    ('alphaCarotene', 0.0000),
    ('arachidonicAcid', 0.0000),
    ('arginine', 0.3576),
    ('ash', 1.4934),
    ('asparticAcid', 0.6080),
    ('betaCarotene', 32.3000),
    ('betaCryptoxanthin', 0.0000),
    ('betaine', 0.2660),
    ('butyricAcid', 0.3975),
    ('caffeine', 0.0000),
    ('calcium', 273.9800),
    ('calories', 153.1400),
    ('capricAcid', 0.2280),
    ('caproicAcid', 0.2010),
    ('caprylicAcid', 0.1060),
    ('carbohydrates', 0.4864),
    ('cholesterol', 39.9000),
    ('choline', 6.2700),
    ('copper', 0.0118),
    ('cysteine', 0.0475),
    ('deltaTocopherol', 0.0000),
    ('dha', 0.0000),
    ('dihydrophylloquinone', 0.0000),
    ('dpa', 0.0000),
    ('epa', 0.0000),
    ('erucicAcid', 0.0000),
    ('fat', 12.5932),
    ('fiber', 0.0000),
    ('fluoride', 13.2620),
    ('folateDfe', 6.8400),
    ('folicAcid', 0.0000),
    ('foodFolate', 6.8400),
    ('gadoleicAcid', 0.0000),
    ('gammaTocopherol', 0.0000),
    ('glutamicAcid', 2.3150),
    ('glycine', 0.1630),
    ('histidine', 0.3321),
    ('iron', 0.2584),
    ('isoleucine', 0.5875),
    ('kilojoules', 639.9200),
    ('lactose', 0.0874),
    ('lauricAcid', 0.2056),
    ('leucine', 0.9063),
    ('linoleicAcid', 0.2193),
    ('luteinZeaxanthin', 0.0000),
    ('lycopene', 0.0000),
    ('lysine', 0.7874),
    ('magnesium', 10.6400),
    ('maltose', 0.0570),
    ('manganese', 0.0038),
    ('methionine', 0.2478),
    ('monosaccharides', 0.1976),
    ('monounsaturatedFat', 3.5686),
    ('myristicAcid', 1.2654),
    ('oleicAcid', 3.0039),
    ('palmiticAcid', 3.7251),
    ('palmitoleicAcid', 0.3815),
    ('parinaricAcid', 0.0000),
    ('phenylalanine', 0.4982),
    ('phosphorus', 194.5600),
    ('polyunsaturatedFat', 0.3580),
    ('potassium', 37.2400),
    ('proline', 1.0663),
    ('protein', 9.4620),
    ('retinol', 98.0400),
    ('saturatedFat', 8.0150),
    ('selenium', 5.2820),
    ('serine', 0.5533),
    ('sodium', 235.9800),
    ('stearicAcid', 1.5227),
    ('sucrose', 0.0912),
    ('theobromine', 0.0000),
    ('threonine', 0.3367),
    ('tryptophan', 0.1216),
    ('tyrosine', 0.4568),
    ('valine', 0.6319),
    ('vitaminA', 100.7000),
    ('vitaminAIu', 380.7600),
    ('vitaminB1', 0.0103),
    ('vitaminB12', 0.3154),
    ('vitaminB2', 0.1425),
    ('vitaminB3', 0.0304),
    ('vitaminB5', 0.1569),
    ('vitaminB6', 0.0281),
    ('vitaminB9', 6.8400),
    ('vitaminC', 0.0000),
    ('vitaminD', 0.2280),
    ('vitaminD3', 0.2280),
    ('vitaminDIu', 9.1200),
    ('vitaminE', 0.1102),
    ('vitaminK', 1.0640),
    ('water', 13.9650),
    ('zinc', 1.1818)
  ) as v(nutrient_id, amount)
 where n.food_id = '0fabc870-8b1c-5120-842a-f58572a3d871' and n.nutrient_id = v.nutrient_id;

-- Requeijão Cremoso Tradicional Vigor Copo 200g (por 30 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 77.7000),
    ('carbohydrates', 0.9900),
    ('fat', 7.2000),
    ('fiber', 0.0000),
    ('protein', 2.2500),
    ('saturatedFat', 4.8000),
    ('sodium', 147.3000),
    ('sugar', 0.9900),
    ('transFat', 0.1800)
  ) as v(nutrient_id, amount)
 where n.food_id = '485814be-3dbc-50b4-b025-7746b716eafc' and n.nutrient_id = v.nutrient_id;

-- Salgadinho de Milho Churrasco Elma Chips Fandangos Pacote 50g (por 35 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 148.0500),
    ('carbohydrates', 19.6000),
    ('fat', 6.6500),
    ('fiber', 1.0850),
    ('protein', 2.2750),
    ('saturatedFat', 1.1550),
    ('sodium', 96.9500),
    ('sugar', 0.0350),
    ('transFat', 0.1050)
  ) as v(nutrient_id, amount)
 where n.food_id = '812e6583-0a08-508c-aff7-9540d501c1d6' and n.nutrient_id = v.nutrient_id;

-- Salgadinho de Trigo Cebola Torcida Pacote 35g (por 50 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.7000),
    ('calories', 283.5000),
    ('carbohydrates', 25.5000),
    ('fiber', 0.8500),
    ('protein', 4.7500)
  ) as v(nutrient_id, amount)
 where n.food_id = 'f3baae70-01e9-592b-a6e2-f84a1f59bacc' and n.nutrient_id = v.nutrient_id;

-- Salsicha Hot-Dog Sadia 500g 10 Unidades (por 50 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('addedSugar', 0.0000),
    ('calories', 103.5000),
    ('carbohydrates', 1.4000),
    ('fat', 8.0000),
    ('fiber', 0.0000),
    ('protein', 6.5000),
    ('saturatedFat', 2.9500),
    ('sodium', 488.0000),
    ('sugar', 0.0000),
    ('transFat', 0.0000)
  ) as v(nutrient_id, amount)
 where n.food_id = 'c235493b-4718-5cb9-8d7d-2e2145bb12fc' and n.nutrient_id = v.nutrient_id;

-- Tapioca Da Terrinha Pacote 500g (por 30 g)
update public.food_nutrients n set amount = v.amount
  from (values
    ('calories', 68.1000),
    ('carbohydrates', 15.6000),
    ('fat', 0.1500),
    ('fiber', 0.1500),
    ('protein', 0.1500),
    ('saturatedFat', 0.1500),
    ('sodium', 57.0000),
    ('transFat', 0.1500)
  ) as v(nutrient_id, amount)
 where n.food_id = '4a5c3d26-691e-5566-ab60-69b57084ec40' and n.nutrient_id = v.nutrient_id;

commit;
