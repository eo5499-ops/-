insert into rex_private.catalog(id,slot,price) values
('round','face',80),
('goggles','face',180),
('beret','head',110),
('wizard','head',350),
('helmet','head',280),
('vest','body',190),
('armor','body',420),
('dye_mint','dye',140),
('dye_white','dye',210)
on conflict(id) do nothing;
